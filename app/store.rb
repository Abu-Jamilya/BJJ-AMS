# frozen_string_literal: true
require 'sqlite3'
require 'fileutils'
require 'date'
require 'time'
require 'securerandom'
require 'set'
require_relative 'promotion'

module Club
  ROOT = File.expand_path('..', __dir__)
  BELTS = {'white'=>'White', 'blue'=>'Blue', 'purple'=>'Purple', 'brown'=>'Brown', 'black'=>'Black'}.freeze
  KINDS = ['Gi', 'No-Gi', 'Open Mat', 'Conditioning'].freeze
  LEVELS = ['Introduced', 'With guidance', 'Independent', 'In sparring'].freeze
  RESULTS = ['Registered', 'Competed', 'Gold', 'Silver', 'Bronze', 'Withdrew'].freeze
  class InputError < StandardError; end
  class Missing < StandardError; end
  class Conflict < StandardError; end

  class Store
    include Promotion

    SCHEMA_VERSION = 13
    # Every table name that may appear in dynamically built SQL.
    TABLES = %w[athletes ranks techniques sessions attendance session_techniques assessments competitions entries rules
                submissions session_templates template_athletes template_techniques measurements series series_techniques divisions matches promotion_conditions
                excusals terms fund_payments breaks].freeze
    AUTO_KEEP_RECENT = 30  # newest automatic backups, whatever their age
    AUTO_KEEP_DAYS = 30    # plus the last backup of each day for this many days
    AUTO_KEEP_WEEKS = 26   # plus the last backup of each week for this many weeks

    attr_reader :dir, :db, :backup_dir
    # Folder outside this Mac (iCloud Drive by default) that gets one copy of the database a day.
    attr_accessor :offsite_dir, :offsite_error
    OFFSITE_KEEP = 30 # daily copies kept there
    OFFSITE_FILE = /\Aclub-\d{4}-\d{2}-\d{2}\.sqlite3\z/.freeze

    # The default off-Mac folder: inside iCloud Drive when it is turned on, otherwise none.
    def self.default_offsite_dir(home = Dir.home)
      icloud = File.join(home, "Library", "Mobile Documents", "com~apple~CloudDocs")
      File.directory?(icloud) ? File.join(icloud, "NU Grappling AMS Backups") : nil
    end

    def self.table!(name)
      raise ArgumentError, "Unknown table #{name}" unless TABLES.include?(name)
      name
    end

    def self.backup_time(name)
      Time.strptime(name[0,15]+' UTC','%Y%m%dT%H%M%S %Z').getlocal
    end

    def initialize(dir, recovery: false)
      @dir = File.expand_path(dir)
      @live_path = File.join(@dir, 'club.sqlite3')
      @backup_dir = File.join(@dir, 'backups')
      FileUtils.mkdir_p(@backup_dir, mode: 0700)
      @lock = File.open(File.join(@dir,'club.lock'), File::RDWR | File::CREAT, 0600)
      raise Conflict, 'The database is already open. Stop the server before restoring.' unless @lock.flock(File::LOCK_EX | File::LOCK_NB)
      return if recovery
      @db = SQLite3::Database.new(@live_path)
      @db.busy_timeout = 5000
      @db.execute('PRAGMA foreign_keys=ON')
      @db.execute('PRAGMA synchronous=FULL')
      version = @db.get_first_value('PRAGMA user_version')
      fresh = version.zero? && @db.get_first_value("SELECT COUNT(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'").zero?
      unless fresh
        verify_identity(@db)
        snapshot('upgrade') if version < SCHEMA_VERSION
      end
      if version < SCHEMA_VERSION
        @db.transaction do
          ((version + 1)..SCHEMA_VERSION).each do |step|
            file = step == 1 ? 'schema.sql' : "schema_v#{step}.sql"
            @db.execute_batch(File.read(File.join(ROOT,'app',file), encoding: 'UTF-8'))
            # Version 3 renamed the starter techniques; later steps rely on the English names.
            translate_starter_techniques if step == 3
          end
        end
      end
      @db.results_as_hash = true
    rescue StandardError
      close
      raise
    end

    def close
      @db.close if @db && !@db.closed?
      @lock.close if @lock && !@lock.closed?
    end

    # --- low-level helpers ---

    def rows(sql, *args)
      @db.execute(sql, args)
    end

    def one(sql, *args)
      rows(sql,*args).first
    end

    def value(sql, *args)
      @db.get_first_value(sql,args)
    end

    def find(table, id)
      one("SELECT * FROM #{Store.table!(table)} WHERE id=?", id)
    end

    # --- athletes, ranks and measurements ---

    def roster
      rows(<<~SQL)
        SELECT a.*,r.belt,r.stripes,r.awarded_on,r.baseline,
          (SELECT COUNT(*) FROM attendance t WHERE t.athlete_id=a.id) visits
        FROM athletes a JOIN ranks r ON r.id=(SELECT MAX(id) FROM ranks WHERE athlete_id=a.id)
        ORDER BY a.active DESC,a.name COLLATE NOCASE,a.id
      SQL
    end

    def current_rank(athlete_id)
      one('SELECT * FROM ranks WHERE athlete_id=? ORDER BY id DESC LIMIT 1', athlete_id)
    end

    def rank_history(athlete_id)
      rows('SELECT * FROM ranks WHERE athlete_id=? ORDER BY id DESC', athlete_id)
    end

    def measurements(athlete_id)
      rows('SELECT * FROM measurements WHERE athlete_id=? ORDER BY measured_on DESC,id DESC', athlete_id)
    end

    def assessments(athlete_id)
      rows('SELECT a.*,t.name FROM assessments a JOIN techniques t ON t.id=a.technique_id WHERE athlete_id=? ORDER BY observed_on DESC,a.id DESC',athlete_id)
    end

    def athlete_sessions(athlete_id)
      rows('SELECT s.* FROM attendance t JOIN sessions s ON s.id=t.session_id WHERE t.athlete_id=? ORDER BY held_on DESC,s.id DESC', athlete_id)
    end

    def technique_exposure(athlete_id)
      rows(<<~SQL, athlete_id)
        SELECT t.id,t.name,COUNT(*) visits FROM attendance a
        JOIN session_techniques st ON st.session_id=a.session_id JOIN techniques t ON t.id=st.technique_id
        WHERE a.athlete_id=? GROUP BY t.id ORDER BY t.name
      SQL
    end

    def rules
      one('SELECT * FROM rules')
    end

    # Promotion readiness lives in promotion.rb (Club::Promotion).

    # --- sessions, templates and techniques ---

    SESSION_ROWS = 'SELECT s.*,(SELECT COUNT(*) FROM attendance a WHERE a.session_id=s.id) attendees FROM sessions s'

    # All sessions, newest first.
    def sessions
      rows("#{SESSION_ROWS} ORDER BY held_on DESC,start_time DESC,id DESC")
    end

    # Sessions up to and including today, newest first.
    def past_sessions(today = Date.today)
      rows("#{SESSION_ROWS} WHERE held_on<=? ORDER BY held_on DESC,start_time DESC,id DESC", today.iso8601)
    end

    # Planned sessions after today, soonest first.
    def upcoming_sessions(today = Date.today, limit: nil)
      sql = "#{SESSION_ROWS} WHERE held_on>? ORDER BY held_on,start_time,id"
      sql += " LIMIT #{Integer(limit)}" if limit
      rows(sql, today.iso8601)
    end

    # Sessions in a date range, grouped by ISO date, in day order.
    def sessions_by_day(from, to)
      rows("#{SESSION_ROWS} WHERE held_on BETWEEN ? AND ? ORDER BY held_on,start_time,id", from.iso8601, to.iso8601)
        .group_by { |r| r['held_on'] }
    end

    def series_list
      today = Date.today.iso8601
      rows(<<~SQL, today, today)
        SELECT r.*, (SELECT COUNT(*) FROM sessions s WHERE s.series_id=r.id AND s.held_on>?) upcoming,
          (SELECT COUNT(*) FROM sessions s WHERE s.series_id=r.id AND s.held_on>? AND s.customized=1) separate
        FROM series r ORDER BY r.starts_on, r.start_time, r.id
      SQL
    end

    def series_technique_ids(series_id)
      rows('SELECT technique_id FROM series_techniques WHERE series_id=?', series_id).map { |r| r['technique_id'] }
    end

    def session_athletes(session_id)
      rows('SELECT a.* FROM athletes a JOIN attendance t ON t.athlete_id=a.id WHERE t.session_id=? ORDER BY name COLLATE NOCASE', session_id)
    end

    def session_technique_list(session_id)
      rows('SELECT t.* FROM techniques t JOIN session_techniques st ON st.technique_id=t.id WHERE st.session_id=? ORDER BY name', session_id)
    end

    LINKS = {
      'sessions' => {'athlete_id'=>'attendance', 'technique_id'=>'session_techniques', parent: 'session_id'},
      'session_templates' => {'athlete_id'=>'template_athletes', 'technique_id'=>'template_techniques', parent: 'template_id'}
    }.freeze

    # IDs of athletes or techniques linked to a session or template, used to prefill its form.
    def linked_ids(owner, column, id)
      link = LINKS.fetch(owner)
      rows("SELECT #{column} FROM #{link.fetch(column)} WHERE #{link[:parent]}=?", id).map { |r| r[column] }
    end

    def templates
      rows('SELECT * FROM session_templates ORDER BY name COLLATE NOCASE, id')
    end

    def template_athlete_names
      rows(<<~SQL).group_by { |row| row['template_id'] }.transform_values { |list| list.map { |r| r['name'] } }
        SELECT t.template_id, a.name FROM template_athletes t
        JOIN athletes a ON a.id=t.athlete_id ORDER BY a.name, a.id
      SQL
    end

    def techniques
      rows('SELECT * FROM techniques ORDER BY name')
    end

    def technique_usage
      rows(<<~SQL)
        SELECT t.*, (SELECT COUNT(*) FROM session_techniques st WHERE st.technique_id=t.id) sessions,
          (SELECT COUNT(*) FROM assessments a WHERE a.technique_id=t.id) reviews
        FROM techniques t ORDER BY category,name
      SQL
    end

    def categories
      rows('SELECT DISTINCT category FROM techniques ORDER BY category').map { |r| r['category'] }
    end

    # --- competitions ---

    def competitions
      rows("SELECT c.*,(SELECT COUNT(*) FROM entries e WHERE e.competition_id=c.id AND e.result!='Withdrew') entrants FROM competitions c ORDER BY event_on DESC,id DESC")
    end

    def competition_entries(competition_id)
      rows('SELECT a.*,e.result FROM entries e JOIN athletes a ON a.id=e.athlete_id WHERE competition_id=? ORDER BY name COLLATE NOCASE', competition_id)
    end

    def athlete_tournaments(athlete_id)
      rows('SELECT c.*,e.result FROM entries e JOIN competitions c ON c.id=e.competition_id WHERE e.athlete_id=? ORDER BY event_on DESC,c.id DESC', athlete_id)
    end

    def athlete_entry(competition_id, athlete_id)
      one('SELECT c.*,e.result FROM competitions c JOIN entries e ON e.competition_id=c.id WHERE c.id=? AND e.athlete_id=?', competition_id, athlete_id)
    end

    def open_competitions(athlete_id)
      rows(<<~SQL, athlete_id)
        SELECT c.* FROM competitions c
        WHERE NOT EXISTS (SELECT 1 FROM entries e WHERE e.competition_id=c.id AND e.athlete_id=?)
        ORDER BY c.event_on DESC,c.name,c.id
      SQL
    end

    # --- leaders and attendance reports ---

    # Names to suggest for "Led by": previous leaders and current athletes.
    def leader_suggestions
      (rows("SELECT DISTINCT leader FROM sessions WHERE leader!='' ORDER BY leader").map { |r| r['leader'] } +
       rows('SELECT name FROM athletes WHERE active=1 ORDER BY name COLLATE NOCASE').map { |r| r['name'] }).uniq { |n| n.downcase }
    end

    # A session counts as held once its date has come and at least one attendee is recorded.
    # Cancelled sessions never count as held.
    HELD = "held_on<=? AND cancelled=0 AND EXISTS (SELECT 1 FROM attendance a WHERE a.session_id=s.id)"

    # Held sessions, each with 'main' set: whether it counts toward the main attendance track.
    def held_sessions(from, to, today = Date.today)
      last = [to, today].min.iso8601
      days = main_days(from, [to, today].min)
      rows("SELECT s.* FROM sessions s WHERE held_on BETWEEN ? AND ? AND #{HELD} ORDER BY held_on,start_time,id", from.iso8601, last, last)
        .each { |s| s['main'] = main_session?(s, days) }
    end

    # ISO dates on which a not-free training counts as a main one: inside a term (every date, until
    # any term is set up) and outside university breaks. Trainings on other days are extra.
    def main_days(from, to)
      days = Set.new
      return days if to < from
      if value('SELECT COUNT(*) FROM terms').zero?
        (from..to).each { |d| days << d.iso8601 }
      else
        rows('SELECT * FROM terms WHERE ends_on>=? AND starts_on<=?', from.iso8601, to.iso8601).each do |t|
          ([Date.iso8601(t['starts_on']), from].max..[Date.iso8601(t['ends_on']), to].min).each { |d| days << d.iso8601 }
        end
      end
      days - break_days(from, to)
    end

    def main_session?(session, days)
      session['optional'].to_i.zero? && session['cancelled'].to_i.zero? && days.include?(session['held_on'])
    end

    # Whether one session counts toward the main attendance track.
    def main_session(session)
      date = Date.iso8601(session['held_on'])
      main_session?(session, main_days(date, date))
    end

    # Per-athlete attendance between two dates, best first, on two tracks. The main track counts
    # only main trainings (see main_days); free trainings, and trainings outside terms or in breaks,
    # are extra. The overall track counts every training held. Sessions held while an athlete was
    # excused are left out of their count, unless they attended anyway.
    # Rows: {athlete:, visits:, held:, excused:, percent:, extra:, free_held:, all_visits:, all_held:, all_percent:}.
    def attendance_report(from, to, today = Date.today)
      all = held_sessions(from, to, today)
      main, free = all.partition { |s| s['main'] }
      attended = Hash.new { |h, k| h[k] = [] } # athlete id => session ids
      unless all.empty?
        rows("SELECT athlete_id, session_id FROM attendance WHERE session_id IN (#{all.map { |r| r['id'].to_i }.join(',')})")
          .each { |r| attended[r['athlete_id']] << r['session_id'] }
      end
      free_ids = free.map { |s| s['id'] }
      excused = excused_days(from, to)
      athletes = rows('SELECT * FROM athletes ORDER BY name COLLATE NOCASE')
        .select { |a| a['active'] == 1 || attended.key?(a['id']) }
      athletes.map do |a|
        mine = attended.fetch(a['id'], [])
        days = excused[a['id']]
        counted = main.reject { |s| days.include?(s['held_on']) && !mine.include?(s['id']) }
        visits = counted.count { |s| mine.include?(s['id']) }
        everything = all.reject { |s| days.include?(s['held_on']) && !mine.include?(s['id']) }
        all_visits = everything.count { |s| mine.include?(s['id']) }
        {athlete: a, visits: visits, held: counted.size, excused: main.size - counted.size,
         extra: (mine & free_ids).size, free_held: free.size,
         percent: counted.empty? ? nil : (100.0 * visits / counted.size).round,
         all_visits: all_visits, all_held: everything.size,
         all_percent: everything.empty? ? nil : (100.0 * all_visits / everything.size).round}
      end.sort_by { |r| [-r[:visits], -r[:extra], r[:athlete]['name'].downcase] }
    end

    # {athlete id => Set of ISO dates they were excused} for a date range. (University breaks need
    # no excusal: trainings in a break are extra, so going home never lowers anyone's attendance.)
    def excused_days(from, to)
      result = Hash.new { |h, k| h[k] = Set.new }
      rows('SELECT * FROM excusals WHERE ends_on>=? AND starts_on<=?', from.iso8601, to.iso8601).each do |e|
        first = [Date.iso8601(e['starts_on']), from].max
        last = [Date.iso8601(e['ends_on']), to].min
        (first..last).each { |d| result[e['athlete_id']] << d.iso8601 }
      end
      result
    end

    # ISO dates inside any break, within a date range.
    def break_days(from, to)
      days = Set.new
      rows('SELECT * FROM breaks WHERE ends_on>=? AND starts_on<=?', from.iso8601, to.iso8601).each do |b|
        ([Date.iso8601(b['starts_on']), from].max..[Date.iso8601(b['ends_on']), to].min).each { |d| days << d.iso8601 }
      end
      days
    end

    def breaks
      rows('SELECT * FROM breaks ORDER BY starts_on DESC, id DESC')
    end

    # The break covering a date, if any.
    def break_on(date = Date.today)
      one('SELECT * FROM breaks WHERE starts_on<=? AND ends_on>=?', date.iso8601, date.iso8601)
    end

    def excusals(athlete_id)
      rows('SELECT * FROM excusals WHERE athlete_id=? ORDER BY starts_on DESC, id DESC', athlete_id)
    end

    # The excusal covering a date (today by default), if any.
    def excused_on(athlete_id, date = Date.today)
      one('SELECT * FROM excusals WHERE athlete_id=? AND starts_on<=? AND ends_on>=? ORDER BY ends_on DESC', athlete_id, date.iso8601, date.iso8601)
    end

    # --- terms and student fund ---

    def terms
      rows('SELECT * FROM terms ORDER BY starts_on DESC, id DESC')
    end

    # The term to create when none covers today: Fall (1 Aug–31 Dec) or Spring (1 Jan–31 Jul).
    def self.automatic_term(today = Date.today)
      if today.month >= 8
        ["Fall #{today.year}", Date.new(today.year, 8, 1).iso8601, Date.new(today.year, 12, 31).iso8601]
      else
        ["Spring #{today.year}", Date.new(today.year, 1, 1).iso8601, Date.new(today.year, 7, 31).iso8601]
      end
    end

    def term_on(date = Date.today)
      one('SELECT * FROM terms WHERE starts_on<=? AND ends_on>=? ORDER BY starts_on DESC', date.iso8601, date.iso8601)
    end

    # The current term, or else the most recent one that has started, or else the next one.
    def default_term(today = Date.today)
      term_on(today) || one('SELECT * FROM terms WHERE starts_on<=? ORDER BY starts_on DESC', today.iso8601) ||
        one('SELECT * FROM terms ORDER BY starts_on')
    end


    # Every active athlete (and anyone who paid) with their payment for a term, by name.
    def fund_overview(term_id)
      rows(<<~SQL, term_id || 0).sort_by { |r| r['name'].downcase }
        SELECT a.id, a.name, a.active, p.id payment_id, p.paid_on, p.amount, p.note
        FROM athletes a LEFT JOIN fund_payments p ON p.athlete_id=a.id AND p.term_id=?
        WHERE a.active=1 OR p.id IS NOT NULL
      SQL
    end

    # --- inactivity ---

    # Active athletes with no attended session in the last N days (and not excused today),
    # longest absence first: {athlete:, last:, days:}.
    def inactive_athletes(today = Date.today)
      limit = rules['inactive_days']
      rows(<<~SQL, today.iso8601).map do |r|
        SELECT a.*, (SELECT MAX(s.held_on) FROM attendance t JOIN sessions s ON s.id=t.session_id
                     WHERE t.athlete_id=a.id AND s.held_on<=? AND s.cancelled=0) last_visit,
               (SELECT MIN(awarded_on) FROM ranks r WHERE r.athlete_id=a.id) since
        FROM athletes a WHERE a.active=1
      SQL
        from = Date.iso8601(r['last_visit'] || r['since'])
        days = (today - from).to_i
        next if days < limit || excused_on(r['id'], today)
        {athlete: r, last: r['last_visit'], days: days}
      end.compact.sort_by { |x| -x[:days] }
    end

    # Held sessions per leader between two dates, most first. Names are matched ignoring case.
    def leader_counts(from, to, today = Date.today)
      held_sessions(from, to, today).reject { |s| s['leader'].strip.empty? }
        .group_by { |s| s['leader'].strip.downcase }
        .map { |_, list| {name: list.first['leader'].strip, sessions: list.size, minutes: list.sum { |s| s['minutes'] }} }
        .sort_by { |r| [-r[:sessions], r[:name].downcase] }
    end

    # --- tournament divisions and brackets ---

    def divisions(competition_id)
      rows(<<~SQL, competition_id)
        SELECT d.*, (SELECT COUNT(*) FROM entries e WHERE e.division_id=d.id AND e.result!='Withdrew') entrants,
          (SELECT COUNT(*) FROM matches m WHERE m.division_id=d.id) matches
        FROM divisions d WHERE competition_id=? ORDER BY d.name COLLATE NOCASE, d.id
      SQL
    end

    # Entrants of a competition with what divisions are decided by: age on the event day,
    # gender, current belt and weight (weigh-in if recorded, otherwise profile weight).
    def entrant_details(competition_id)
      event_on = Date.iso8601(find('competitions', competition_id)['event_on'])
      rows(<<~SQL, competition_id).map { |r| r.merge('age'=>Store.age(r['birth_date'], event_on), 'weight'=>r['weigh_in_kg'] || r['weight_kg']) }
        SELECT a.id, a.name, a.birth_date, a.gender, a.weight_kg, e.result, e.division_id, e.weigh_in_kg, r.belt, r.stripes
        FROM entries e JOIN athletes a ON a.id=e.athlete_id
        JOIN ranks r ON r.id=(SELECT MAX(id) FROM ranks WHERE athlete_id=a.id)
        WHERE e.competition_id=? ORDER BY a.name COLLATE NOCASE
      SQL
    end

    def self.age(birth_date, on)
      return nil if birth_date.nil? || birth_date.empty?
      born = Date.iso8601(birth_date)
      on.year - born.year - ((on.month > born.month || (on.month == born.month && on.day >= born.day)) ? 0 : 1)
    end

    # How long someone has trained, e.g. "2 years 3 months", from the date they started.
    def self.training_length(since, on)
      return nil if since.nil? || since.empty?
      start = Date.iso8601(since)
      months = (on.year - start.year) * 12 + on.month - start.month - (on.day < start.day ? 1 : 0)
      return 'Less than a month' if months < 1
      years, rest = months.divmod(12)
      [years.positive? ? "#{years} #{years == 1 ? 'year' : 'years'}" : nil,
       rest.positive? ? "#{rest} #{rest == 1 ? 'month' : 'months'}" : nil].compact.join(' ')
    end

    # Whether an entrant fits a division. Blank division limits mean "any".
    def self.fits?(division, entrant)
      return false if !division['gender'].empty? && division['gender'] != entrant['gender']
      belts = division['belts'].split(',')
      return false if !belts.empty? && !belts.include?(entrant['belt'])
      [['age_min','age_max','age'], ['weight_min','weight_max','weight']].all? do |min, max, key|
        v = entrant[key]
        next true if division[min].nil? && division[max].nil?
        next false if v.nil?
        (division[min].nil? || v >= division[min]) && (division[max].nil? || v <= division[max])
      end
    end

    def matches(division_id)
      rows(<<~SQL, division_id)
        SELECT m.*, a1.name name1, a2.name name2 FROM matches m
        LEFT JOIN athletes a1 ON a1.id=m.athlete1_id LEFT JOIN athletes a2 ON a2.id=m.athlete2_id
        WHERE division_id=? ORDER BY round, slot
      SQL
    end

    # --- deletion ---

    # Rows removed with each record, as [table, condition] pairs, children first. Each condition has one ? for the id.
    DEPENDENTS = {
      'athletes' => [['matches', 'division_id IN (SELECT division_id FROM entries WHERE athlete_id=?)'],
                     ['attendance', 'athlete_id=?'], ['assessments', 'athlete_id=?'], ['entries', 'athlete_id=?'],
                     ['template_athletes', 'athlete_id=?'], ['ranks', 'athlete_id=?'], ['measurements', 'athlete_id=?'],
                   ['excusals', 'athlete_id=?'], ['fund_payments', 'athlete_id=?']],
    'terms' => [['fund_payments', 'term_id=?']],
    'excusals' => [],
    'fund_payments' => [],
      'sessions' => [['attendance', 'session_id=?'], ['session_techniques', 'session_id=?']],
      'session_templates' => [['template_athletes', 'template_id=?'], ['template_techniques', 'template_id=?']],
      'competitions' => [['matches', 'division_id IN (SELECT id FROM divisions WHERE competition_id=?)'],
                         ['entries', 'competition_id=?'], ['divisions', 'competition_id=?']],
      'techniques' => [['session_techniques', 'technique_id=?'], ['assessments', 'technique_id=?'],
                       ['template_techniques', 'technique_id=?'], ['series_techniques', 'technique_id=?']],
      'assessments' => [],
      'measurements' => [],
      'breaks' => []
    }.freeze

    COUNT_LABELS = {'attendance'=>'attendance records', 'assessments'=>'old assessments', 'entries'=>'tournament results',
                    'template_athletes'=>'template places', 'ranks'=>'rank records', 'measurements'=>'measurements',
                    'session_techniques'=>'session topic links', 'template_techniques'=>'template topic links',
                    'series_techniques'=>'repeating-training topic links', 'matches'=>'bracket matches (brackets must be generated again)',
                    'divisions'=>'divisions', 'excusals'=>'excused absences', 'fund_payments'=>'student fund payments'}.freeze

    # What deleting this record would also remove, for the confirmation page.
    def dependents(table, id)
      DEPENDENTS.fetch(table).map { |child, condition| [COUNT_LABELS.fetch(child), value("SELECT COUNT(*) FROM #{child} WHERE #{condition}", id)] }
                             .reject { |_, n| n.zero? }
    end

    # Removes a record and everything that refers to it. Call inside a transaction.
    def delete_record(table, id)
      DEPENDENTS.fetch(table).each { |child, condition| rows("DELETE FROM #{child} WHERE #{condition}", id) }
      rows("DELETE FROM #{Store.table!(table)} WHERE id=?", id)
      raise Missing unless @db.changes == 1
    end

    def prune_submissions(keep_days = 90)
      rows('DELETE FROM submissions WHERE created_on < ?', (Date.today - keep_days).iso8601)
    end

    # --- backups ---

    def backups
      Dir.children(@backup_dir).select { |f| f.match?(/\A\d{8}T\d{12}Z-[0-9a-f]{6}-(auto|manual|safety|upgrade|delete)\.sqlite3\z/) }.sort.reverse
    end

    # Copies the database into offsite_dir once a day, so a lost or broken Mac does not take the
    # club records with it. Keeps the last OFFSITE_KEEP days. Returns the new file name, or nil.
    def offsite_copy(today = Date.today)
      return unless @offsite_dir
      FileUtils.mkdir_p(@offsite_dir, mode: 0700)
      name = "club-#{today.iso8601}.sqlite3"
      return if File.exist?(File.join(@offsite_dir, name))
      copy_to_file(@db, File.join(@offsite_dir, name))
      offsite_copies.drop(OFFSITE_KEEP).each { |f| File.unlink(File.join(@offsite_dir, f)) }
      name
    end

    # Daily copies in offsite_dir, newest first.
    def offsite_copies
      return [] unless @offsite_dir && File.directory?(@offsite_dir)
      Dir.children(@offsite_dir).grep(OFFSITE_FILE).sort.reverse
    end

    def snapshot(kind, source = @db)
      stamp = Time.now.utc.strftime('%Y%m%dT%H%M%S%6NZ')
      name = "#{stamp}-#{SecureRandom.hex(3)}-#{kind}.sqlite3"
      target = File.join(@backup_dir,name)
      copy_to_file(source,target)
      prune_auto_backups if kind == 'auto'
      name
    end

    # Keeps the newest automatic backups, then the last one of each day and of each week,
    # so a busy evening of edits cannot push out last month's copies.
    def prune_auto_backups(today = Date.today)
      autos = backups.select { |f| f.end_with?('-auto.sqlite3') } # newest first
      keep = autos.first(AUTO_KEEP_RECENT)
      days, weeks = {}, {}
      autos.each do |f|
        d = Store.backup_time(f).to_date
        age = (today - d).to_i
        if age < AUTO_KEEP_DAYS
          keep << f unless days[d]
          days[d] = true
        elsif age < AUTO_KEEP_WEEKS * 7
          week = [d.cwyear, d.cweek]
          keep << f unless weeks[week]
          weeks[week] = true
        end
      end
      (autos - keep).each { |f| File.unlink(File.join(@backup_dir,f)) }
    end

    def restore(path)
      raise Conflict, 'Close the live database before restoring.' if @db
      raise InputError, 'File not found.' unless File.file?(path)
      raise InputError, 'Choose a backup file.' if File.exist?(@live_path) && File.identical?(path,@live_path)
      source = SQLite3::Database.new(path, readonly: true)
      verify(source)
      staged = File.join(@dir, "restore-#{SecureRandom.hex(8)}.sqlite3")
      copy_to_file(source,staged)
      safety = preserve_current if File.exist?(@live_path)
      %w[-journal -wal -shm].each do |suffix|
        sidecar = @live_path+suffix
        File.unlink(sidecar) if File.exist?(sidecar)
      end
      File.rename(staged,@live_path)
      safety
    ensure
      source.close if source
      FileUtils.rm_f(staged) if staged
    end

    private

    # Version 1 seeded six Russian starter techniques; later versions give them English names.
    def translate_starter_techniques
      starters = [
        [1,'Удержание сбоку','Side control','Контроль','Control'],
        [2,'Контроль спины','Back control','Контроль','Control'],
        [3,'Переход в маунт','Transition to mount','Переходы','Transitions'],
        [4,'Проход открытого гарда','Open guard pass','Гард','Guard'],
        [5,'Удержание гарда','Guard retention','Гард','Guard'],
        [6,'Выход из удержания','Pin escape','Защита','Escapes']
      ]
      starters.each do |id, old_name, name, old_category, category|
        next unless @db.get_first_value('SELECT id FROM techniques WHERE id=? AND name=?',[id,old_name])
        # Keep both IDs and their history if the coach already added this English name.
        candidate = name
        suffix = 0
        while @db.get_first_value('SELECT id FROM techniques WHERE name=? AND id!=?',[candidate,id])
          suffix += 1
          candidate = "#{name} (club starter #{suffix})"
        end
        @db.execute('UPDATE techniques SET name=?,category=CASE WHEN category=? THEN ? ELSE category END WHERE id=?',
                    [candidate,old_category,category,id])
      end
    end

    def preserve_current
      current = SQLite3::Database.new(@live_path)
      begin
        verify(current)
        File.join(@backup_dir,snapshot('safety',current))
      rescue SQLite3::CorruptException, SQLite3::NotADatabaseException, InputError
        # Keep unreadable bytes and their recovery journals before replacing them.
        saved = File.join(@backup_dir,"damaged-#{Time.now.utc.strftime('%Y%m%dT%H%M%S')}-#{SecureRandom.hex(3)}")
        Dir.mkdir(saved,0700)
        [@live_path,@live_path+'-journal',@live_path+'-wal',@live_path+'-shm'].each do |file|
          FileUtils.copy_file(file,File.join(saved,File.basename(file))) if File.file?(file)
        end
        saved
      ensure
        current.close
      end
    end

    def copy_to_file(source, target)
      temp = target+'.partial'
      copy = SQLite3::Database.new(temp)
      begin
        transfer(copy,source)
        verify(copy)
      ensure
        copy.close
      end
      File.rename(temp,target)
    ensure
      FileUtils.rm_f(temp) if temp
    end

    def transfer(destination, source)
      job = SQLite3::Backup.new(destination,'main',source,'main')
      status = job.step(-1)
      raise IOError, "SQLite could not finish copying the database (#{status})." unless status == 101
    ensure
      job.finish if job
    end

    def verify_identity(database)
      unless database.get_first_value('PRAGMA application_id') == 1314211661 && (1..SCHEMA_VERSION).cover?(database.get_first_value('PRAGMA user_version'))
        raise InputError, 'This database format or version is unsupported.'
      end
    end

    def verify(database)
      verify_identity(database)
      raise InputError, 'The backup failed its integrity check.' unless database.get_first_value('PRAGMA integrity_check') == 'ok' && database.execute('PRAGMA foreign_key_check').empty?
      version = database.get_first_value('PRAGMA user_version')
      required = %w[athletes ranks techniques sessions attendance session_techniques assessments competitions entries rules submissions]
      required += %w[session_templates template_athletes template_techniques] if version >= 2
      required << 'measurements' if version >= 4
      required += %w[series series_techniques] if version >= 5
      required += %w[divisions matches] if version >= 6
      required << 'promotion_conditions' if version >= 8
      required += %w[excusals terms fund_payments] if version >= 10
      required << %q(breaks) if version >= 12
      names = database.execute("SELECT name FROM sqlite_master WHERE type='table'").flatten
      raise InputError, 'The backup is missing required club tables.' unless (required - names).empty?
    end
  end
end
