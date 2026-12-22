# frozen_string_literal: true

class Product::CallAvailabilitySchedule
  RECURRING_HORIZON = 8.weeks

  def initialize(product)
    @product = product
  end

  def upcoming_intervals
    explicit = product.call_availabilities.upcoming.ordered_chronologically.pluck(:start_time, :end_time)
    recurring = recurring_intervals(from: Time.current, through: RECURRING_HORIZON.from_now)
    group_intervals(explicit + recurring)
  end

  def covers?(start_time, end_time)
    return false unless start_time && end_time && start_time < end_time

    explicit = product.call_availabilities.where("start_time <= ? AND end_time >= ?", end_time, start_time).pluck(:start_time, :end_time)
    # The picker shows the whole interval when its start is inside the horizon.
    # A booking later in that final interval must follow the same boundary.
    horizon = RECURRING_HORIZON.from_now
    recurring = recurring_intervals(from: start_time, through: end_time).reject { |interval_start, _| interval_start > horizon }
    group_intervals(explicit + recurring).any? { |interval| interval[:start_time] <= start_time && interval[:end_time] >= end_time }
  end

  private
    attr_reader :product

    def recurring_intervals(from:, through:)
      return [] if from > through

      zone = Time.find_zone!(product.user.timezone)
      rules = product.call_availability_rules.to_a.group_by(&:day_of_week)
      closed_dates = product.call_availability_exceptions.pluck(:date).to_set
      start_date = from.in_time_zone(zone).to_date
      end_date = through.in_time_zone(zone).to_date

      start_date.upto(end_date).flat_map do |date|
        next [] if closed_dates.include?(date)

        rules.fetch(date.wday, []).filter_map do |rule|
          start_at = local_time(zone, date, rule.start_time)
          end_date = rule.end_time == "00:00" ? date.next_day : date
          end_at = local_time(zone, end_date, rule.end_time)
          next unless start_at < end_at
          next if end_at < from || start_at > through

          [start_at, end_at]
        end
      end
    end

    def local_time(zone, date, clock)
      hour, minute = clock.split(":").map(&:to_i)
      # Use the first real minute after a clock change for either boundary.
      # An interval entirely inside the gap then has zero duration.
      clock_time = Time.utc(date.year, date.month, date.day, hour, minute)
      clock_time += 1.minute while zone.tzinfo.periods_for_local(clock_time).empty?
      zone.local(clock_time.year, clock_time.month, clock_time.day, clock_time.hour, clock_time.min)
    end

    def group_intervals(pairs)
      pairs.sort_by(&:first).each_with_object([]) do |(start_time, end_time), grouped|
        if grouped.empty? || start_time > grouped.last[:end_time]
          grouped << { start_time:, end_time: }
        else
          grouped.last[:end_time] = [grouped.last[:end_time], end_time].max
        end
      end
    end
end
