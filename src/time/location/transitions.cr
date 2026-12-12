# crystal: strict

class Time::Location
  # Creates a `Location` instance named *name* with fixed *offset* in seconds
  # from UTC.
  def self.fixed(name : String, offset : Int32) : Location
    new name, [Zone.new(name, offset, false)]
  end

  # Creates a `Location` instance with fixed *offset* in seconds from UTC.
  #
  # The formatted *offset* is used as name.
  def self.fixed(offset : Int32) : self
    zone = Zone.new(nil, offset, false)
    new zone.name, [zone]
  end

  # Creates a `Location` instance named *name* with the given POSIX TZ string
  # *str*, as defined in [POSIX.1-2024 Section 8.3](https://pubs.opengroup.org/onlinepubs/9799919799/basedefs/V1_chap08.html).
  #
  # *str* must begin with a standard time designator followed by a time offset;
  # implementation-defined TZ strings beginning with a colon, as well as names
  # from the time zone database, are not supported.
  #
  # If *str* designates a daylight saving time, then the transition times must
  # also be present. A TZ string like `"PST8PDT"` alone is considered invalid,
  # since no default transition rules are assumed.
  #
  # ```
  # location = Time::Location.posix_tz("America/New_York", "EST5EDT,M3.2.0,M11.1.0")
  # Time.utc(2025, 3, 9, 6).in(location)  # => 2025-03-09 01:00:00.0 -05:00 America/New_York
  # Time.utc(2025, 3, 9, 7).in(location)  # => 2025-03-09 03:00:00.0 -04:00 America/New_York
  # Time.utc(2025, 11, 2, 5).in(location) # => 2025-11-02 01:00:00.0 -04:00 America/New_York
  # Time.utc(2025, 11, 2, 6).in(location) # => 2025-11-02 01:00:00.0 -05:00 America/New_York
  # ```
  def self.posix_tz(name : String, str : String) : TZLocation
    zones = Array(Location::Zone).new(initial_capacity: 2)
    tz_args = TZ.parse(str, zones, true) || raise ArgumentError.new("Invalid TZ string: #{str}")
    TZLocation.new(name, zones, str, *tz_args)
  end

  # Loads the `Location` with the given *name*.
  #
  # ```
  # location = Time::Location.load("Europe/Berlin")
  # ```
  #
  # *name* is understood to be a location name in the IANA Time
  # Zone database, such as `"America/New_York"`. As special cases,
  # `"UTC"`, `"Etc/UTC"` and empty string (`""`) return `Location::UTC`, and
  # `"Local"` returns `Location.local`.
  #
  # The implementation uses a list of system-specific paths to look for a time
  # zone database.
  # The first time zone database entry matching the given name that is
  # successfully loaded and parsed is returned.
  # Typical paths on Unix-based operating systems are `/usr/share/zoneinfo/`,
  # `/usr/share/lib/zoneinfo/`, or `/usr/lib/locale/TZ/`.
  #
  # A time zone database may not be present on all systems, especially non-Unix
  # systems. In this case, you may need to distribute a copy of the database
  # with an application that depends on time zone data being available.
  #
  # A custom lookup path can be set as environment variable `TZDIR`(`ZONEINFO`
  # is also supported as legacy option).
  # The path can point to the root of a directory structure or an
  # uncompressed ZIP file, each representing the time zone database using files
  # and folders of the expected names.
  #
  # Example:
  #
  # ```
  # Time::Location.load("Custom/Location")
  # ```
  #
  # If the `TZDIR` environment variable is `"/usr/share/zoneinfo"` this tries to
  # load the file `/usr/share/zoneinfo/Custom/Location`.
  #
  # If the `TZDIR` environment variable is `"/path/to/zoneinfo.zip"` this tries
  # to load the file `Custom/Location` in the uncompressed ZIP file at
  # `/path/to/zoneinfo.zip`.
  #
  # If the location name cannot be found, `InvalidLocationNameError` is raised.
  # If the loader encounters a format error in the time zone database,
  # `InvalidTZDataError` is raised.
  #
  # Files are cached based on the modification time, so subsequent request for
  # the same location name will most likely return the same instance of
  # `Location`, unless the time zone database has been updated in between.
  #
  # - `.load?` returns `nil` if the location is unavailable.
  def self.load(name : String) : Location
    load?(name) { |source| raise InvalidLocationNameError.new(name, source) }
  end

  # :ditto:
  #
  # Returns `nil` if the location is unavailable.
  # Raises `InvalidLocationNameError` if the name is invalid.
  # Raises `InvalidTZDataError` if the loader encounters a format error in the
  # time zone database.
  #
  # - `.load` raises if the location is unavailable.
  def self.load?(name : String) : Location?
    load?(name) { return }
  end

  # :nodoc:
  def initialize(@name : String, @zones : Array(Zone), @transitions : Array(ZoneTransition) = [] of ZoneTransition)
    @cached_zone = lookup_first_zone
    @cached_range = {Int64::MIN, @zones.size <= 1 ? Int64::MAX : Int64::MIN}
  end

  protected def transitions : Array(ZoneTransition)
    @transitions
  end

  # Returns the time zone offset observed at *time*.
  def lookup(time : Time) : Zone
    lookup(time.to_unix)
  end

  # Returns the time zone offset observed at *unix_seconds*.
  #
  # *unix_seconds* expresses the number of seconds since UNIX epoch
  # (`1970-01-01 00:00:00Z`).
  def lookup(unix_seconds : Int) : Zone
    unless @cached_range[0] <= unix_seconds < @cached_range[1]
      @cached_zone, @cached_range = lookup_with_boundaries(unix_seconds)
    end

    @cached_zone
  end

  # :nodoc:
  def lookup_with_boundaries(unix_seconds : Int) : {Zone, {Int64, Int64}}
    case
    when zones.empty?
      {Zone::UTC, {Int64::MIN, Int64::MAX}}
    when transitions.empty?
      {lookup_first_zone, {Int64::MIN, Int64::MAX}}
    when unix_seconds < transitions.first.when
      {lookup_first_zone, {Int64::MIN, transitions.first.when}}
    when unix_seconds >= transitions.last.when
      transition = transitions.last
      {zones[transition.index], {transition.when, Int64::MAX}}
    else
      lookup_within_fixed_transitions(unix_seconds)
    end
  end

  private def lookup_within_fixed_transitions(unix_seconds : Int) : {Zone, {Int64, Int64}}
    tx_index = transitions.bsearch_index do |transition|
      transition.when > unix_seconds
    end.not_nil!

    tx_index -= 1 unless tx_index == 0
    transition = transitions[tx_index]
    range_end = transitions[tx_index + 1]?.try(&.when) || Int64::MAX

    {zones[transition.index], {transition.when, range_end}}
  end

  # Returns the time zone to use for times before the first transition
  # time, or when there are no transition times.
  #
  # The reference implementation in localtime.c from
  # http:#www.iana.org/time-zones/repository/releases/tzcode2013g.tar.gz
  # implements the following algorithm for these cases:
  # 1) If the first zone is unused by the transitions, use it.
  # 2) Otherwise, if there are transition times, and the first
  #    transition is to a zone in daylight time, find the first
  #    non-daylight-time zone before and closest to the first transition
  #    zone.
  # 3) Otherwise, use the first zone that is not daylight time, if
  #    there is one.
  # 4) Otherwise, use the first zone.
  private def lookup_first_zone : Zone
    unless transitions.any? { |tx| tx.index == 0 }
      return zones.first
    end

    if (tx = transitions[0]?) && zones[tx.index].dst?
      index = tx.index
      while index > 0
        index -= 1
        zone = zones[index]
        return zone unless zone.dst?
      end
    end

    first_zone_without_dst = zones.find { |tx| !tx.dst? }

    first_zone_without_dst || zones.first
  end

  # Returns `true` if this location equals to `UTC`.
  def utc? : Bool
    self == UTC
  end

  # Returns `true` if this location equals to `Time::Location.local`.
  def local? : Bool
    self == Location.local
  end

  # Returns `true` if this location has a fixed offset.
  #
  # Locations returned by `Location.posix_tz` have a fixed offset if the TZ
  # string specifies either no daylight saving time at all, or an all-year
  # daylight saving time (e.g. `"EST5EDT,0/0,J365/25"`).
  def fixed? : Bool
    zones.size <= 1
  end
end
