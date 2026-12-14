# frozen_string_literal: true
require_relative 'xlsx'

module Club
  # Excel downloads for the administrator: roster, attendance, sessions, competitions, student fund.
  class Exports
    NAMES = %w[roster attendance sessions competitions fund].freeze

    def initialize(store, query)
      @store, @query = store, query
    end

    # Returns [file name, xlsx bytes] or raises Missing.
    def build(name)
      raise Missing unless NAMES.include?(name)
      filename, sheets = send(name)
      [filename, XLSX.build(sheets)]
    end

    private

    # A term (?term=ID), a month (?month=YYYY-MM) or else the current month: [label, from, to].
    def period
      if @query['term'].to_s.match?(/\A\d+\z/)
        t = @store.find('terms', @query['term'].to_i) || (raise Missing)
        return [t['name'].downcase.gsub(/[^a-z0-9]+/, '-'), Date.iso8601(t['starts_on']), Date.iso8601(t['ends_on'])]
      end
      month = begin
        @query['month'].to_s =~ /\A(\d{4})-(\d{2})\z/ ? Date.new($1.to_i, $2.to_i, 1) : Date.new(Date.today.year, Date.today.month, 1)
      rescue ArgumentError
        Date.new(Date.today.year, Date.today.month, 1)
      end
      [month.strftime('%Y-%m'), month, month.next_month - 1]
    end

    def roster
      today = Date.today
      rows = @store.roster.map do |a|
        excused = @store.excused_on(a['id'])
        [a['first_name'].to_s.empty? ? a['name'] : a['first_name'], a['last_name'], a['nu_id'], a['phone'], a['telegram'].to_s.empty? ? '' : "@#{a['telegram']}", a['club'], a['team_group'],
         a['gender'], a['birth_date'], Store.age(a['birth_date'], today), a['training_since'],
         Store.training_length(a['training_since'], today), BELTS[a['belt']], a['stripes'], a['weight_kg'], a['height_cm'],
         a['active'] == 1 ? 'Active' : 'Paused', excused ? excused['reason'] : '', a['visits']]
      end
      ["roster-#{today.iso8601}.xlsx",
       [['Roster', ['First name', 'Surname', 'NU ID', 'Phone', 'Telegram', 'Club', 'Group', 'Gender', 'Date of birth', 'Age', 'Started training',
                    'Training for', 'Belt', 'Stripes', 'Weight (kg)', 'Height (cm)', 'Status', 'Excused now', 'All visits'], rows]]]
    end

    def attendance
      label, from, to = period
      report = @store.attendance_report(from, to)
      rows = report.map do |r|
        [r[:athlete]['name'], r[:visits], r[:held], r[:percent], r[:extra], r[:all_visits], r[:all_held], r[:all_percent], r[:excused], r[:athlete]['active'] == 1 ? 'Active' : 'Paused']
      end
      leaders = @store.leader_counts(from, to).map { |l| [l[:name], l[:sessions], (l[:minutes] / 60.0).round(1)] }
      ["attendance-#{label}.xlsx",
       [['Attendance', ['Athlete', 'Main sessions attended', 'Main sessions held', 'Main attendance %', 'Extra sessions attended',
                        'All sessions attended', 'All sessions held', 'Overall attendance %', 'Excused sessions', 'Status'], rows],
        ['Led by', ['Leader', 'Sessions led', 'Hours'], leaders]]]
    end

    def sessions
      label, from, to = period
      list = @store.sessions_by_day(from, to).values.flatten
      names = @store.rows(<<~SQL, from.iso8601, to.iso8601).group_by { |r| r['session_id'] }
        SELECT t.session_id, a.name FROM attendance t JOIN athletes a ON a.id=t.athlete_id
        JOIN sessions s ON s.id=t.session_id WHERE s.held_on BETWEEN ? AND ? ORDER BY a.name
      SQL
      rows = list.map do |s|
        d = Date.iso8601(s['held_on'])
        start = s['start_time'].to_s
        finish = if start.empty? then ''
                 else
                   h, m = start.split(':').map(&:to_i)
                   total = (h * 60 + m + s['minutes']) % 1440
                   format('%02d:%02d', total / 60, total % 60)
                 end
        attendees = (names[s['id']] || []).map { |r| r['name'] }
        [s['held_on'], d.strftime('%a'), start, finish, s['kind'], s['title'], s['leader'], s['optional'] == 1 ? 'Free' : 'Main',
         s['cancelled'] == 1 ? "Cancelled#{s['cancel_reason'].empty? ? '' : ": #{s['cancel_reason']}"}" : '', attendees.size, attendees.join(', ')]
      end
      ["sessions-#{label}.xlsx",
       [['Sessions', ['Date', 'Day', 'Start', 'End', 'Format', 'Name', 'Led by', 'Type', 'Cancelled', 'Attendees', 'Who came'], rows]]]
    end

    def competitions
      rows = @store.rows(<<~SQL).map { |r| r.values_at('competition', 'event_on', 'place', 'name', 'division', 'weigh_in_kg', 'result') }
        SELECT c.name competition, c.event_on, c.place, a.name, d.name division, e.weigh_in_kg, e.result
        FROM entries e JOIN competitions c ON c.id=e.competition_id JOIN athletes a ON a.id=e.athlete_id
        LEFT JOIN divisions d ON d.id=e.division_id ORDER BY c.event_on DESC, c.name, a.name
      SQL
      ["competitions-#{Date.today.iso8601}.xlsx",
       [['Results', ['Competition', 'Date', 'Location', 'Athlete', 'Division', 'Weigh-in (kg)', 'Result'], rows]]]
    end

    def fund
      term = @query['term'].to_s.match?(/\A\d+\z/) ? @store.find('terms', @query['term'].to_i) : @store.default_term
      raise Missing unless term
      rows = @store.fund_overview(term['id']).map do |r|
        [r['name'], r['paid_on'] ? 'Paid' : 'Not paid', r['paid_on']]
      end
      ["student-fund-#{term['name'].downcase.gsub(/[^a-z0-9]+/, '-')}.xlsx",
       [[term['name'], ['Athlete', 'Status', 'Marked paid on'], rows]]]
    end
  end
end
