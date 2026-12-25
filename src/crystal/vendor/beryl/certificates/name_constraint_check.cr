require "./certificate"
require "./service_identity"
require "./work_budget"

module Crystal::Beryl::Certificates
  # Applies one CA's name constraints (RFC 5280 §4.2.1.10) to the names of
  # a certificate below it.
  #
  # - dNSName: a constraint `example.com` covers that name and every name
  #   ending in `.example.com`; an empty constraint covers every name. A
  #   constraint with a wildcard or a leading period is malformed.
  #   A presented wildcard `*.base` is inside a permitted subtree only when
  #   all of it is (base within the subtree), and hits an excluded subtree
  #   when any name it could match would (base within the subtree, or the
  #   subtree within `*.base`), which closes CVE-2025-61727.
  # - iPAddress: address and mask of 8 or 16 bytes, the mask contiguous.
  # - rfc822Name: a mailbox (`user@host`, the local part compared exactly),
  #   a host (`host`, every mailbox there) or a domain (`.domain`, every
  #   mailbox at a host below it); an asterisk is a literal character.
  # - uniformResourceIdentifier: the URI's host against `host` or `.domain`.
  # - directoryName: the subject name, and directory names in the subject
  #   alternative names, must begin with the constraint's relative names.
  #
  # Email addresses in the subject's emailAddress attributes count as
  # rfc822Name. A constraint of a kind Beryl does not process (otherName,
  # x400Address, ediPartyName, registeredID) refuses any certificate that
  # carries a name of that kind, and is harmless otherwise.
  #
  # Every comparison is counted against a budget shared by the whole
  # validation, so a certificate with thousands of names under thousands of
  # constraints is refused instead of taking quadratic time. One check reads
  # each certificate's names and each issuer's constraints once, and decides
  # each pair of them once, however many paths lead through them.
  class NameConstraintCheck
    # Raised inside the check when the budget runs out.
    class BudgetExhausted < Exception
    end

    # :nodoc:
    #
    # One name of a certificate, read once: *host* in lowercase and without a
    # leading `*.`, *local_part* for a mailbox, *list_of_relative_names* for
    # a directory name.
    record PresentedName,
      name : GeneralName,
      is_well_formed : Bool = true,
      host : String = "",
      is_wildcard : Bool = false,
      local_part : String = "",
      list_of_relative_names : Array(Bytes) = [] of Bytes

    # :nodoc:
    #
    # One subtree of the constraints, read once. *host* is in lowercase, with
    # the leading period of a domain; *local_part* is `nil` unless the
    # constraint is one mailbox.
    record Subtree,
      value : Bytes,
      host : String = "",
      local_part : String? = nil,
      list_of_relative_names : Array(Bytes) = [] of Bytes

    # :nodoc:
    #
    # The subtrees of one issuer by the kind of name they constrain.
    # *constraints* is kept so that its lists, the key of the check's cache,
    # stay in memory.
    class SubtreesByKind
      getter constraints : NameConstraints
      getter permitted : Array(Array(Subtree))
      getter excluded : Array(Array(Subtree))

      def initialize(@constraints : NameConstraints)
        kind_count = GeneralName::Kind.values.size
        @permitted = Array.new(kind_count) { [] of Subtree }
        @excluded = Array.new(kind_count) { [] of Subtree }
      end
    end

    getter comparison_count : Int64 = 0

    @names_by_certificate : Hash(Certificate, Array(PresentedName)) = Hash(Certificate, Array(PresentedName)).new.compare_by_identity
    @subtrees_by_constraints : Hash({UInt64, UInt64}, SubtreesByKind) = Hash({UInt64, UInt64}, SubtreesByKind).new
    @violation_by_pair : Hash({UInt64, UInt64}, String?) = Hash({UInt64, UInt64}, String?).new

    def initialize(@largest_comparison_count : Int64, @work_budget : WorkBudget = WorkBudget.new(UInt64::MAX))
    end

    # Returns why *constraints* are malformed, or `nil` when they are
    # well formed.
    def self.malformed_reason(constraints : NameConstraints) : String?
      permitted = constraints.list_of_permitted_subtrees
      excluded = constraints.list_of_excluded_subtrees
      return "name constraints with neither permitted nor excluded subtrees" if permitted.nil? && excluded.nil?
      return "name constraints with an empty permittedSubtrees" if permitted && permitted.empty?
      return "name constraints with an empty excludedSubtrees" if excluded && excluded.empty?
      return "a name constraint subtree with minimum or maximum (RFC 5280 §4.2.1.10)" if constraints.has_subtree_with_bounds

      {permitted, excluded}.each do |list|
        next unless list
        list.each do |constraint|
          if reason = malformed_constraint_reason(constraint)
            return reason
          end
        end
      end
      nil
    end

    private def self.malformed_constraint_reason(constraint : GeneralName) : String?
      case constraint.kind
      when .domain_name?
        text = constraint.text
        return nil if text.empty?
        return "a dNSName constraint #{PeerText.quoted(constraint.value)} is not a host name" unless ServiceIdentity.valid_host_name?(text)
      when .internet_protocol_address?
        value = constraint.value
        return "an iPAddress constraint of #{value.size} bytes" unless value.size == 8 || value.size == 32
        return "an iPAddress constraint whose mask is not contiguous" unless contiguous_mask?(value[value.size // 2, value.size // 2])
      when .electronic_mail_address?
        return "an rfc822Name constraint #{PeerText.quoted(constraint.value)} is malformed" unless valid_mail_constraint?(constraint.text)
      when .uniform_resource_identifier?
        text = constraint.text
        host = text.starts_with?('.') ? text[1..] : text
        return "a URI constraint #{PeerText.quoted(constraint.value)} is not a host or domain" unless ServiceIdentity.valid_host_name?(host)
      end
      nil
    end

    private def self.contiguous_mask?(mask : Bytes) : Bool
      seen_zero = false
      mask.each do |byte|
        8.times do |bit|
          if (byte >> (7 - bit)) & 1 == 1
            return false if seen_zero
          else
            seen_zero = true
          end
        end
      end
      true
    end

    private def self.valid_mail_constraint?(text : String) : Bool
      return false if text.empty?

      at_count = text.count('@')
      return false if at_count > 1
      if at_count == 1
        local, host = text.split('@', 2)
        !local.empty? && ServiceIdentity.valid_host_name?(host)
      else
        ServiceIdentity.valid_host_name?(text.starts_with?('.') ? text[1..] : text)
      end
    end

    # Returns why *certificate*'s names break *constraints*, or `nil` when
    # every name is allowed. *constraints* must be well formed.
    def violation(constraints : NameConstraints, certificate : Certificate) : String?
      @work_budget.charge(WorkBudget::CONSTRAINT_PAIR_COST)
      subtrees = subtrees_of(constraints)
      @violation_by_pair.fetch({subtrees.object_id, certificate.object_id}) do |pair|
        @violation_by_pair[pair] = first_violation(subtrees, names_of(certificate))
      end
    end

    private def first_violation(subtrees : SubtreesByKind, list_of_names : Array(PresentedName)) : String?
      @work_budget.charge(list_of_names.size.to_u64 * WorkBudget::CONSTRAINED_NAME_COST)

      list_of_names.each do |presented|
        kind = presented.name.kind
        excluded = subtrees.excluded[kind.value]
        permitted = subtrees.permitted[kind.value]
        next if excluded.empty? && permitted.empty?

        case kind
        when .domain_name?, .internet_protocol_address?, .electronic_mail_address?, .uniform_resource_identifier?, .directory_name?
          return "the #{kind} #{describe(presented)} is malformed and cannot be checked against the name constraints" unless presented.is_well_formed
          if excluded.any? { |subtree| hits_excluded?(presented, subtree) }
            return "the #{kind} #{describe(presented)} is excluded by the name constraints"
          end
          unless permitted.empty? || permitted.any? { |subtree| within?(presented, subtree) }
            return "the #{kind} #{describe(presented)} is outside the permitted name constraints"
          end
        else
          return "the certificate has a #{kind} name, a kind of name constraint Beryl does not process"
        end
      end
      nil
    end

    private def names_of(certificate : Certificate) : Array(PresentedName)
      @names_by_certificate.fetch(certificate) do
        list_of_names = [] of PresentedName
        subject = certificate.subject
        unless subject.empty?
          list_of_names << read_name(GeneralName.new(GeneralName::Kind::DirectoryName, subject.encoded, subject))
          subject.list_of_values(ObjectIdentifiers::EMAIL_ADDRESS).each do |attribute|
            if value = attribute.string_value
              list_of_names << read_name(GeneralName.new(GeneralName::Kind::ElectronicMailAddress, value))
            end
          end
        end
        certificate.list_of_subject_alternative_names.try(&.each { |name| list_of_names << read_name(name) })
        @names_by_certificate[certificate] = list_of_names
      end
    end

    private def subtrees_of(constraints : NameConstraints) : SubtreesByKind
      permitted = constraints.list_of_permitted_subtrees
      excluded = constraints.list_of_excluded_subtrees
      @subtrees_by_constraints.fetch({permitted.try(&.object_id) || 0_u64, excluded.try(&.object_id) || 0_u64}) do |lists|
        subtrees = SubtreesByKind.new(constraints)
        permitted.try(&.each { |constraint| subtrees.permitted[constraint.kind.value] << read_subtree(constraint) })
        excluded.try(&.each { |constraint| subtrees.excluded[constraint.kind.value] << read_subtree(constraint) })
        @subtrees_by_constraints[lists] = subtrees
      end
    end

    private def read_name(name : GeneralName) : PresentedName
      charge_reading(name)
      case name.kind
      when .domain_name?
        text = name.text.downcase
        is_wildcard = text.starts_with?("*.")
        host = is_wildcard ? text[2..] : text
        PresentedName.new(name, is_well_formed: ServiceIdentity.valid_host_name?(host), host: host, is_wildcard: is_wildcard)
      when .internet_protocol_address?
        PresentedName.new(name, is_well_formed: name.value.size == 4 || name.value.size == 16)
      when .electronic_mail_address?
        if mailbox = split_mailbox(name.text)
          PresentedName.new(name, host: mailbox[1], local_part: mailbox[0])
        else
          PresentedName.new(name, is_well_formed: false)
        end
      when .uniform_resource_identifier?
        host = uri_host(name.text)
        PresentedName.new(name, is_well_formed: !host.nil?, host: host || "")
      when .directory_name?
        PresentedName.new(name, list_of_relative_names: encoded_relative_names(name))
      else
        PresentedName.new(name)
      end
    end

    private def read_subtree(constraint : GeneralName) : Subtree
      charge_reading(constraint)
      case constraint.kind
      when .domain_name?, .uniform_resource_identifier?
        Subtree.new(constraint.value, host: constraint.text.downcase)
      when .electronic_mail_address?
        local_part, at_sign, host = constraint.text.partition('@')
        if at_sign.empty?
          Subtree.new(constraint.value, host: local_part.downcase)
        else
          Subtree.new(constraint.value, host: host.downcase, local_part: local_part)
        end
      when .directory_name?
        Subtree.new(constraint.value, list_of_relative_names: encoded_relative_names(constraint))
      else
        Subtree.new(constraint.value)
      end
    end

    private def charge_reading(name : GeneralName) : Nil
      relative_name_count = name.directory_name.try(&.list_of_relative_names.size) || 0
      @work_budget.charge_name_reading(name.value.size.to_u32, relative_name_count.to_u32)
    end

    private def encoded_relative_names(name : GeneralName) : Array(Bytes)
      directory_name = name.directory_name
      return [] of Bytes unless directory_name

      directory_name.list_of_relative_names.map { |relative_name| DistinguishedName.encode_relative_name(relative_name) }
    end

    # The name of *presented* for a message, at most once for each pair of a
    # certificate and an issuer.
    private def describe(presented : PresentedName) : String
      @work_budget.charge(WorkBudget::PRINTED_NAME_COST)
      presented.name.to_s
    end

    private def count_comparison(subtree : Subtree) : Nil
      @comparison_count += 1
      raise BudgetExhausted.new if @comparison_count > @largest_comparison_count
      @work_budget.charge_name_comparison(subtree.value.size.to_u32, subtree.list_of_relative_names.size.to_u32)
    end

    # Whether every name that *presented* stands for lies in *subtree*.
    private def within?(presented : PresentedName, subtree : Subtree) : Bool
      count_comparison(subtree)
      inside?(presented, subtree)
    end

    # Whether some name that *presented* stands for lies in *subtree*: for a
    # wildcard also when the subtree lies below it.
    private def hits_excluded?(presented : PresentedName, subtree : Subtree) : Bool
      count_comparison(subtree)
      inside?(presented, subtree) || (presented.is_wildcard && below?(subtree.host, presented.host))
    end

    private def inside?(presented : PresentedName, subtree : Subtree) : Bool
      host = presented.host
      case presented.name.kind
      when .domain_name?
        subtree.host.empty? || host == subtree.host || below?(host, subtree.host)
      when .internet_protocol_address?
        address_within?(presented.name.value, subtree.value)
      when .electronic_mail_address?, .uniform_resource_identifier?
        if local_part = subtree.local_part
          presented.local_part == local_part && host == subtree.host
        elsif subtree.host.starts_with?('.')
          host.ends_with?(subtree.host)
        else
          host == subtree.host
        end
      when .directory_name?
        prefix = subtree.list_of_relative_names
        names = presented.list_of_relative_names
        prefix.size <= names.size && prefix.each_with_index.all? { |relative_name, index| relative_name == names[index] }
      else
        false
      end
    end

    # Whether *name* ends with a period and *base*.
    private def below?(name : String, base : String) : Bool
      period_index = name.bytesize - base.bytesize - 1
      period_index >= 0 && name.byte_at(period_index) == '.'.ord && name.ends_with?(base)
    end

    private def address_within?(address : Bytes, address_and_mask : Bytes) : Bool
      half = address_and_mask.size // 2
      return false unless address.size == half

      address.each_with_index.all? do |byte, index|
        mask = address_and_mask[half + index]
        byte & mask == address_and_mask[index] & mask
      end
    end

    private def split_mailbox(text : String) : {String, String}?
      return nil unless text.count('@') == 1

      local_part, _, host = text.partition('@')
      return nil if local_part.empty? || !ServiceIdentity.valid_host_name?(host)
      {local_part, host.downcase}
    end

    # The host of a URI with an authority (`scheme://[userinfo@]host[:port]...`),
    # lowercase, or `nil` when the URI has none or the host is not a name.
    private def uri_host(text : String) : String?
      scheme_end = text.index("://")
      return nil unless scheme_end && scheme_end > 0

      authority_start = scheme_end + 3
      authority_end = (authority_start...text.size).find { |index| {'/', '?', '#'}.includes?(text[index]) } || text.size
      authority = text[authority_start, authority_end - authority_start]
      at = authority.rindex('@')
      host_and_port = at ? authority[at + 1..] : authority
      return nil if host_and_port.starts_with?('[')
      host = host_and_port.split(':', 2).first.downcase
      ServiceIdentity.valid_host_name?(host) ? host : nil
    end
  end
end
