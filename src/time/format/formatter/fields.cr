# crystal: strict

struct Time::Format
  struct Formatter
    def initialize(@time : Time, @io : IO)
    end

    def year : Nil
      pad4(time.year, '0')
    end

    def year_modulo_100 : Nil
      pad2(time.year % 100, '0')
    end

    def year_divided_by_100 : Nil
      io << time.year // 100
    end

    def full_or_short_year : Nil
      year
    end

    def calendar_week_year : Nil
      pad4(time.calendar_week[0], '0')
    end

    def calendar_week_year_modulo100 : Nil
      pad2(time.calendar_week[0] % 100, '0')
    end

    def month : Nil
      io << time.month
    end

    def month_zero_padded : Nil
      pad2 time.month, '0'
    end

    def month_blank_padded : Nil
      pad2 time.month, ' '
    end

    def month_name : Nil
      io << get_month_name
    end

    def month_name_upcase : Nil
      io << get_month_name.upcase
    end

    def short_month_name : Nil
      io << get_short_month_name
    end

    def short_month_name_upcase : Nil
      io << get_short_month_name.upcase
    end

    def calendar_week_week : Nil
      pad2(time.calendar_week[1], '0')
    end

    def day_of_month : Nil
      io << time.day
    end

    def day_of_month_zero_padded : Nil
      pad2 time.day, '0'
    end

    def day_of_month_blank_padded : Nil
      pad2 time.day, ' '
    end

    def day_name : Nil
      io << get_day_name
    end

    def day_name_upcase : Nil
      io << get_day_name.upcase
    end

    def short_day_name : Nil
      io << get_short_day_name
    end

    def short_day_name_upcase : Nil
      io << get_short_day_name.upcase
    end

    def short_day_name_with_comma? : Nil
      short_day_name
      char ','
      whitespace
    end

    def day_of_year_zero_padded : Nil
      pad3 time.day_of_year, '0'
    end

    def hour_24_zero_padded : Nil
      pad2 time.hour, '0'
    end

    def hour_24_blank_padded : Nil
      pad2 time.hour, ' '
    end

    def hour_12_zero_padded : Nil
      h = (time.hour % 12)
      pad2 (h == 0 ? 12 : h), '0'
    end

    def hour_12_blank_padded : Nil
      h = (time.hour % 12)
      pad2 (h == 0 ? 12 : h), ' '
    end

    def minute : Nil
      pad2 time.minute, '0'
    end

    def second : Nil
      pad2 time.second, '0'
    end

    def milliseconds : Nil
      pad3 time.millisecond, '0'
    end

    def microseconds : Nil
      pad6 time.nanosecond // 1000, '0'
    end

    def nanoseconds : Nil
      pad9 time.nanosecond, '0'
    end

    def second_fraction : Nil
      nanoseconds
    end

    def second_fraction?(fraction_digits : Int = 9) : Nil
      case fraction_digits
      when 0
      when 3 then char '.'; milliseconds
      when 6 then char '.'; microseconds
      when 9 then char '.'; nanoseconds
      else
        raise ArgumentError.new("Invalid fraction digits: #{fraction_digits}")
      end
    end

    def am_pm : Nil
      io << (time.hour < 12 ? "am" : "pm")
    end

    def am_pm_upcase : Nil
      io << (time.hour < 12 ? "AM" : "PM")
    end

    def day_of_week_monday_1_7 : Nil
      io << time.day_of_week.value
    end

    def day_of_week_sunday_0_6 : Nil
      io << time.day_of_week.value % 7
    end

    def unix_seconds : Nil
      io << time.to_unix
    end

    def time_zone_colon_with_seconds : Nil
      time_zone_colon(with_seconds: true)
    end

    def time_zone_gmt : Nil
      io << "GMT"
    end
  end
end
