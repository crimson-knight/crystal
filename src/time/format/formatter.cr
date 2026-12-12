require "./pattern"

struct Time::Format
  # :nodoc:
  struct Formatter
    include Pattern

    getter io : IO
    getter time : Time

    def time_zone(with_seconds = false) : Nil
      time_zone_offset(format_seconds: with_seconds)
    end

    def time_zone_z_or_offset(**options) : Nil
      if time.utc?
        io << 'Z'
      else
        time_zone_offset(**options)
      end
    end

    def time_zone_offset(force_colon = false, allow_colon = true, format_seconds = false, parse_seconds = true)
      time.zone.format(io, with_colon: force_colon, with_seconds: format_seconds)
    end

    def time_zone_colon(with_seconds = false) : Nil
      time_zone_offset(force_colon: true, format_seconds: with_seconds)
    end

    def time_zone_rfc2822 : Nil
      time_zone_offset(allow_colon: false)
    end

    def time_zone_gmt_or_rfc2822(**options) : Nil
      if time.utc? || time.location.name.in?("UT", "GMT")
        time_zone_gmt
      else
        time_zone_rfc2822
      end
    end

    def time_zone_name(zone = false) : Nil
      if zone
        io << time.zone.name
      else
        io << time.location
      end
    end

    def char(char, *alternatives) : Nil
      io << char
    end

    def char?(char, *alternatives)
      char(char, *alternatives)
    end

    def whitespace : Nil
      io << ' '
    end

    def get_month_name
      MONTH_NAMES[time.month - 1]
    end

    def get_short_month_name
      get_month_name[0, 3]
    end

    def get_day_name
      DAY_NAMES[time.day_of_week.value % 7]
    end

    def get_short_day_name
      get_day_name[0, 3]
    end

    def pad2(value, padding) : Nil
      io << padding if value < 10
      io << value
    end

    def pad3(value, padding) : Nil
      io << padding if value < 100
      pad2 value, padding
    end

    def pad4(value, padding) : Nil
      io << padding if value < 1000
      pad3 value, padding
    end

    def pad6(value, padding) : Nil
      io << padding if value < 100000
      io << padding if value < 10000
      pad4 value, padding
    end

    def pad9(value, padding) : Nil
      io << padding if value < 100000000
      io << padding if value < 10000000
      io << padding if value < 1000000
      pad6 value, padding
    end
  end
end

require "./formatter/fields"
