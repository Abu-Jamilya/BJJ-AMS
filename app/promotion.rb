# frozen_string_literal: true

module Club
  # What a promotion condition can measure. Everything is counted in the athlete's current rank
  # period: from the tracking start (or the day after the last promotion) up to today or the award date.
  METRICS = {
    'main_pct'      => {label: 'Main-session attendance', unit: '%', max: 100},
    'main_sessions' => {label: 'Main sessions attended', unit: ''},
    'free_sessions' => {label: 'Free sessions attended', unit: ''},
    'all_sessions'  => {label: 'All sessions attended', unit: ''},
    'competitions'  => {label: 'Competitions entered', unit: ''},
    'medals'        => {label: 'Medals won', unit: ''},
    'months'        => {label: 'Months at current rank', unit: ''},
    'bonus'         => {label: 'Bonus points', unit: ''}
  }.freeze
  MEDALS = %w[Gold Silver Bronze].freeze
  # Results that mean the athlete did not actually compete.
  NOT_COMPETED = %w[Registered Withdrew].freeze

  # Promotion readiness, mixed into Store.
  module Promotion
    # Conditions grouped as {'stripe'=>[[path 1 conditions], [path 2], ...], 'belt'=>[...]}.
    def promotion_rules
      grouped = rows('SELECT * FROM promotion_conditions ORDER BY target, path, position, id').group_by { |c| c['target'] }
      %w[stripe belt].to_h do |target|
        [target, (grouped[target] || []).group_by { |c| c['path'] }.sort.map(&:last)]
      end
    end

    # Measurements for one athlete between two ISO dates.
    def promotion_metrics(athlete_id, since, last)
      # Main sessions held in the period, leaving out cancelled ones and days the athlete was
      # excused (unless they attended anyway).
      excused = excused_days(Date.iso8601(since), Date.iso8601(last))[athlete_id]
      main_held = rows(<<~SQL, athlete_id, since, last).count { |s| s['mine'] == 1 || !excused.include?(s['held_on']) }
        SELECT s.held_on, EXISTS (SELECT 1 FROM attendance a WHERE a.session_id=s.id AND a.athlete_id=?) mine
        FROM sessions s WHERE optional=0 AND cancelled=0 AND held_on BETWEEN ? AND ?
        AND EXISTS (SELECT 1 FROM attendance a WHERE a.session_id=s.id)
      SQL
      attended = rows(<<~SQL, athlete_id, since, last)
        SELECT s.optional, COUNT(*) n FROM attendance a JOIN sessions s ON s.id=a.session_id
        WHERE a.athlete_id=? AND s.held_on BETWEEN ? AND ? GROUP BY s.optional
      SQL
      main = attended.find { |r| r['optional'] == 0 }&.fetch('n') || 0
      free = attended.find { |r| r['optional'] == 1 }&.fetch('n') || 0
      results = rows(<<~SQL, athlete_id, since, last).map { |r| r['result'] }
        SELECT e.result FROM entries e JOIN competitions c ON c.id=e.competition_id
        WHERE e.athlete_id=? AND c.event_on BETWEEN ? AND ?
      SQL
      competed = results.reject { |r| NOT_COMPETED.include?(r) }
      medals = MEDALS.to_h { |m| [m, competed.count(m)] }
      from, to = Date.iso8601(since), Date.iso8601(last)
      months = (to.year * 12 + to.month) - (from.year * 12 + from.month) - (to.day < from.day ? 1 : 0)
      w = rules
      bonus_parts = {
        'free sessions' => [free, w['bonus_free']],
        'competitions' => [competed.size, w['bonus_competition']],
        'gold' => [medals['Gold'], w['bonus_gold']],
        'silver' => [medals['Silver'], w['bonus_silver']],
        'bronze' => [medals['Bronze'], w['bonus_bronze']]
      }.reject { |_, (n, _)| n.zero? }
      bonus = bonus_parts.values.sum { |n, pts| n * pts }
      {
        'main_pct' => main_held.zero? ? nil : (100.0 * main / main_held).round,
        'main_sessions' => main, 'free_sessions' => free, 'all_sessions' => main + free,
        'competitions' => competed.size, 'medals' => medals.values.sum, 'months' => [months, 0].max,
        'bonus' => bonus.round(1), 'main_held' => main_held, 'medal_counts' => medals, 'bonus_parts' => bonus_parts
      }
    end

    # Progress toward the next stripe or belt. `upto` limits counting, e.g. to a backdated award date.
    # Returns nil at black belt.
    def progress(athlete_id, rank = current_rank(athlete_id), upto: Date.today)
      belt = rank['belt']
      return if belt == 'black'
      next_belt = rank['stripes'] == 4
      from = Date.iso8601(rank['awarded_on'])
      from += 1 if rank['baseline'] == 0
      since, last = from.iso8601, upto.iso8601
      m = promotion_metrics(athlete_id, since, last)
      target = next_belt ? 'belt' : 'stripe'
      paths = promotion_rules[target].map do |conditions|
        checks = conditions.map do |c|
          actual = m[c['metric']]
          {metric: c['metric'], label: METRICS.dig(c['metric'], :label) || c['metric'], unit: METRICS.dig(c['metric'], :unit).to_s,
           goal: c['value'], actual: actual, met: !actual.nil? && actual >= c['value']}
        end
        {checks: checks, met: !checks.empty? && checks.all? { |x| x[:met] }}
      end
      ready_path = paths.index { |p| p[:met] }
      {belt: next_belt ? BELTS.keys[BELTS.keys.index(belt)+1] : belt, stripes: next_belt ? 0 : rank['stripes']+1,
       target: target, since: since, metrics: m, paths: paths, ready: !ready_path.nil?,
       ready_path: ready_path && ready_path + 1, visits: m['main_sessions'], bonus: m['bonus']}
    end
  end
end
