# frozen_string_literal: true
require_relative 'store'
require_relative 'tournaments'

module Club
  # Validates a submitted form and applies it to the database. Each public save runs in one
  # transaction and is idempotent per submission token, so a double-click cannot save twice.
  class Actions
    include TournamentActions

    MAX_ID = 2_147_483_647

    # Records that can be deleted from their own page, and where to go afterwards.
    DELETABLE = {'athletes'=>'athletes', 'sessions'=>'sessions', 'templates'=>'session_templates',
                 'competitions'=>'competitions', 'techniques'=>'techniques'}.freeze

    def initialize(store, params)
      @store, @params = store, params
    end

    def save(path)
      token = field('submission', max: 64)
      raise InputError, 'Reopen the form and try again.' unless token.match?(/\A[0-9a-f]{32}\z/)
      previous = @store.value('SELECT location FROM submissions WHERE token=?',token)
      return previous if previous
      location = nil
      @store.db.transaction(:immediate) do
        location = dispatch(path)
        @store.rows('INSERT INTO submissions(token,location,created_on) VALUES (?,?,?)',token,location,Date.today.iso8601)
        @store.prune_submissions
      end
      location
    end

    private

    def dispatch(path)
      case path
      when %r{\A/athletes/(new|\d+/edit)\z} then athlete(edit_id($1))
      when %r{\A/sessions/(new|\d+/edit)\z} then session(edit_id($1))
      when %r{\A/templates/(new|\d+/edit)\z} then session_template(edit_id($1))
      when %r{\A/series/(new|\d+/edit)\z} then series(edit_id($1))
      when %r{\A/series/(\d+)/delete\z} then delete_series($1.to_i)
      when %r{\A/templates/(\d+)/use\z}
        raise Missing unless @store.find('session_templates',$1.to_i)
        session(nil)
      when %r{\A/competitions/(new|\d+/edit)\z} then competition(edit_id($1))
      when %r{\A/techniques/(new|\d+/edit)\z} then technique(edit_id($1))
when %r{\A/competitions/(\d+)/divisions/new\z} then division($1.to_i, nil)
when %r{\A/divisions/(\d+)/edit\z} then division(nil, $1.to_i)
when %r{\A/divisions/(\d+)/delete\z} then delete_division($1.to_i)
when %r{\A/competitions/(\d+)/entrants\z} then save_entrants($1.to_i)
when %r{\A/competitions/(\d+)/divisions/assign\z} then auto_assign($1.to_i)
when %r{\A/divisions/(\d+)/bracket\z} then generate_bracket($1.to_i)
when %r{\A/divisions/(\d+)/bracket/delete\z} then clear_bracket($1.to_i)
when %r{\A/matches/(\d+)\z} then record_match($1.to_i)
      when %r{\A/athletes/(\d+)/tournaments/(new|\d+/edit)\z} then athlete_tournament($1.to_i,edit_id($2))
      when %r{\A/athletes/(\d+)/tournaments/(\d+)/delete\z} then remove_entry($1.to_i,$2.to_i)
      when %r{\A/athletes/(\d+)/promote\z} then promote($1.to_i)
      when %r{\A/athletes/(\d+)/promotions/(\d+)/delete\z} then undo_promotion($1.to_i,$2.to_i)
      when %r{\A/measurements/(\d+)/delete\z} then remove_observation('measurements',$1.to_i)
      when %r{\A/athletes/(\d+)/excusals/new\z} then excusal($1.to_i, nil)
      when %r{\A/excusals/(\d+)/edit\z} then excusal(nil, $1.to_i)
      when %r{\A/excusals/(\d+)/delete\z} then remove_observation('excusals',$1.to_i)
      when %r{\A/sessions/(\d+)/cancel\z} then cancel_session($1.to_i)
      when %r{\A/sessions/(\d+)/restore\z} then restore_session($1.to_i)
      when '/schedule/cancel' then cancel_range
      when %r{\A/terms/(new|\d+/edit)\z} then term(edit_id($1))
      when %r{\A/terms/breaks/(new|\d+/edit)\z} then break_period(edit_id($1))
      when %r{\A/terms/breaks/(\d+)/delete\z}
        @store.delete_record('breaks',$1.to_i)
        '/terms'
      when %r{\A/terms/(\d+)/delete\z}
        @store.delete_record('terms',$1.to_i)
        '/terms'
      when %r{\A/athletes/(\d+)/fund/(\d+|current)/toggle\z} then toggle_fund($1.to_i,$2)
      when '/settings/alerts'
        write('rules', 1, 'inactive_days' => number('inactive_days', 1..365))
        '/settings'
      when %r{\A/(#{DELETABLE.keys.join('|')})/(\d+)/delete\z}
        @store.delete_record(DELETABLE.fetch($1),$2.to_i)
        "/#{$1}"
      when '/settings/rules' then rules
      else raise Missing
      end
    end

    def edit_id(segment)
      segment == 'new' ? nil : segment.split('/').first.to_i
    end

    # --- field parsing ---

    def field(key, max: 200, optional: false)
      v = @params.fetch(key,[]).first.to_s.strip
      raise InputError, 'Complete the required fields.' if v.empty? && !optional
      raise InputError, "Use at most #{max} characters in this field." if v.length > max
      v
    end

    def choice(key, choices)
      v = field(key)
      raise InputError, 'Choose a value from the list.' unless choices.include?(v)
      v
    end

    def number(key, range)
      raw = field(key)
      v = raw.to_i
      raise InputError, "Enter a whole number from #{range.begin} to #{range.end}." unless raw.match?(/\A\d+\z/) && range.cover?(v)
      v
    end

    def day(key, future: false)
      raw = field(key)
      date = Date.iso8601(raw)
      raise InputError, 'Check the date.' unless date.iso8601 == raw && (1900..2199).cover?(date.year)
      raise InputError, 'The record date cannot be in the future.' if !future && date > Date.today
      raw
    rescue ArgumentError
      raise InputError, 'Enter a complete date.'
    end

    def measurement(key, label, maximum)
      raw = field(key, optional:true).tr(',', '.')
      return nil if raw.empty?
      unless raw.match?(/\A\d+(?:\.\d)?\z/) && raw.to_f.positive? && raw.to_f <= maximum
        raise InputError, "#{label} must be greater than zero and at most #{maximum}, with up to one decimal place."
      end
      raw.to_f
    end

    def ids(key, table)
      raw = @params.fetch(key,[]).uniq
      valid = @store.rows("SELECT id FROM #{Store.table!(table)}").map { |r| r['id'].to_s }
      raise InputError, 'One of the selected items is no longer available.' unless (raw-valid).empty?
      raw.map(&:to_i)
    end

    def version
      number('version',1..MAX_ID)
    end

    # Inserts, or updates with an optimistic version check so two windows cannot overwrite each other.
    def write(table, id, attrs)
      Store.table!(table)
      cols = attrs.keys
      if id
        @store.rows("UPDATE #{table} SET #{cols.map { |c| c+'=?' }.join(',')},version=version+1 WHERE id=? AND version=?", *attrs.values,id,version)
        unless @store.db.changes == 1
          raise Missing unless @store.find(table,id)
          raise Conflict, 'This record changed in another window. Reopen it before editing.'
        end
        id
      else
        @store.rows("INSERT INTO #{table}(#{cols.join(',')}) VALUES (#{(['?']*cols.size).join(',')})",*attrs.values)
        @store.db.last_insert_row_id
      end
    end

    def require_athlete(id)
      @store.find('athletes',id) || (raise Missing)
    end

    # --- athletes ---

    def athlete(id)
      creating = id.nil?
      before = creating ? {} : require_athlete(id)
      attrs = {'team_group'=>field('team_group',optional:true,max:80),
        'notes'=>field('notes',optional:true,max:4000),'active'=>number('active',0..1)}
      if @params.key?('first_name')
        first, last = field('first_name',max:60), field('last_name',max:60)
        attrs.merge!('first_name'=>first,'last_name'=>last,'name'=>"#{first} #{last}")
      else
        attrs['name'] = field('name',max:100)
        attrs.merge!('first_name'=>attrs['name'],'last_name'=>'')
      end
      if @params.key?('nu_id')
        nu_id = field('nu_id',optional:true,max:20).delete(' ')
        raise InputError, 'The NU ID must be 6 to 12 digits.' unless nu_id.empty? || nu_id.match?(/\A\d{6,12}\z/)
        taken = nu_id.empty? ? nil : @store.one('SELECT name FROM athletes WHERE nu_id=? AND id!=?', nu_id, id || 0)
        raise InputError, "NU ID #{nu_id} already belongs to #{taken['name']}." if taken
        attrs['nu_id'] = nu_id
      end
      if @params.key?('training_since')
        attrs['training_since'] = field('training_since', optional:true).empty? ? nil : day('training_since')
      end
      attrs['club'] = field('club', optional:true, max:120) if @params.key?('club')
      if @params.key?('phone')
        phone = field('phone', optional:true, max:30).squeeze(' ')
        raise InputError, 'Write the phone number with digits only, e.g. +7 707 123 4567.' unless phone.empty? || phone.match?(/\A\+?[0-9][0-9 ()-]{5,24}\z/)
        attrs['phone'] = phone
      end
      if @params.key?('telegram')
        telegram = field('telegram', optional:true, max:60).sub(%r{\A(https?://)?(t\.me|telegram\.me)/}i, '').delete_prefix('@')
        raise InputError, 'A Telegram username has 4 to 32 letters, digits or underscores.' unless telegram.empty? || telegram.match?(/\A[A-Za-z0-9_]{4,32}\z/)
        attrs['telegram'] = telegram
      end
      attrs['weight_kg'] = measurement('weight_kg', 'Weight (kg)', 1000) if @params.key?('weight_kg')
      attrs['height_cm'] = measurement('height_cm', 'Height (cm)', 300) if @params.key?('height_cm')
      if @params.key?('birth_date')
        attrs['birth_date'] = field('birth_date', optional:true).empty? ? nil : day('birth_date')
      end
      if @params.key?('gender')
        gender = field('gender', optional:true)
        raise InputError, 'Choose a gender from the list.' unless gender.empty? || GENDERS.include?(gender)
        attrs['gender'] = gender
      end
      id = write('athletes',id,attrs)
      record_measurement(id, before, attrs)
      if creating || @params.key?('belt')
        belt = choice('belt',BELTS.keys)
        stripe = number('stripes',0..4)
        since = day('awarded_on')
        if creating
          @store.rows('INSERT INTO ranks(athlete_id,belt,stripes,awarded_on,baseline) VALUES (?,?,?,?,1)',id,belt,stripe,since)
        else
          rank = @store.current_rank(id)
          raise Conflict, 'A promotion has already been recorded. Reopen the profile.' unless rank['baseline'] == 1
          @store.rows('UPDATE ranks SET belt=?,stripes=?,awarded_on=? WHERE id=?',belt,stripe,since,rank['id'])
        end
      end
      "/athletes/#{id}"
    end

    # Adds a dated history row whenever weight or height changes to a new recorded value.
    def record_measurement(id, before, attrs)
      return unless attrs.key?('weight_kg') || attrs.key?('height_cm')
      weight = attrs.fetch('weight_kg', before['weight_kg'])
      height = attrs.fetch('height_cm', before['height_cm'])
      return if weight.nil? && height.nil?
      return if weight == before['weight_kg'] && height == before['height_cm']
      measured_on = @params.key?('measured_on') ? day('measured_on') : Date.today.iso8601
      @store.rows('INSERT INTO measurements(athlete_id,measured_on,weight_kg,height_cm) VALUES (?,?,?,?)',id,measured_on,weight,height)
    end

    # --- sessions and templates ---

    # Saves a held or planned session. Planned (future) sessions cannot have attendance yet.
    def session(id)
      held_on = day('held_on', future: true)
      athletes = ids('athlete','athletes')
      if id && @store.find('sessions', id)&.fetch('cancelled') == 1 && !athletes.empty?
        raise InputError, 'This session is cancelled. Restore it before recording attendance.'
      end
      if held_on > Date.today.iso8601 && !athletes.empty?
        raise InputError, 'Attendance can be recorded on or after the session date. Save the planned session without athletes.'
      end
      attrs = training_attributes.merge('held_on'=>held_on)
      # A session of a repeating training edited on its own stays linked to the training, but is
      # marked customized so later changes to the training leave it as the coach set it.
      attrs['customized'] = 1 if id && @store.find('sessions', id)&.fetch('series_id')
      id = write('sessions', id, attrs)
      replace_links('attendance', 'session_id', id, athletes)
      replace_links('session_techniques', 'session_id', id, ids('technique','techniques'))
      "/sessions/#{id}"
    end

    MAX_SERIES_DAYS = 366
    MAX_SERIES_SESSIONS = 400

    # A repeating training: one planned session per chosen weekday, either between two dates or
    # for a number of sessions ("12 sessions from 12 January").
    def series(id)
      weekdays = @params.fetch('weekday', []).uniq
      raise InputError, 'Choose at least one day of the week.' if weekdays.empty?
      raise InputError, 'Choose days from the list.' unless weekdays.all? { |d| d.match?(/\A[1-7]\z/) }
      days = weekdays.map(&:to_i)
      starts_on = day('starts_on', future: true)
      count = optional_number('count', 'Number of sessions', 1..MAX_SERIES_SESSIONS)
      if count
        # The end date is the day of the last of those sessions, counting from today at the earliest.
        first = [Date.iso8601(starts_on), Date.today].max
        date = first - 1
        count.times { date += 1; date += 1 until days.include?(date.cwday) }
        ends_on = date.iso8601
      else
        ends_on = day('ends_on', future: true)
      end
      raise InputError, 'The end date must be on or after the start date.' if ends_on < starts_on
      if (Date.iso8601(ends_on) - Date.iso8601(starts_on)).to_i > MAX_SERIES_DAYS
        raise InputError, 'A repeating training can cover at most one year. Create another one for the following year.'
      end
      attrs = training_attributes.merge('weekdays'=>days.sort.join(','), 'starts_on'=>starts_on, 'ends_on'=>ends_on)
      techniques = ids('technique','techniques')
      id = write('series', id, attrs)
      replace_links('series_techniques', 'series_id', id, techniques)
      sync_series(id)
      '/schedule'
    end

    SERIES_FIELDS = %w[kind title minutes notes club start_time leader optional].freeze

    # Brings the training's upcoming sessions in line with it, in place: existing sessions keep
    # their identity and are updated; sessions are added only for new dates and removed only for
    # dates the training no longer covers. Sessions that already happened, have attendance, or were
    # edited on their own are never changed.
    def sync_series(id)
      series = @store.find('series', id)
      today = Date.today.iso8601
      days = series['weekdays'].split(',').map(&:to_i)
      first = [Date.iso8601(series['starts_on']), Date.today].max
      wanted = (first..Date.iso8601(series['ends_on'])).select { |d| days.include?(d.cwday) }.map(&:iso8601)
      raise InputError, "This would create more than #{MAX_SERIES_SESSIONS} sessions. Choose fewer days or a shorter period." if wanted.size > MAX_SERIES_SESSIONS
      sessions = @store.rows(<<~SQL, id)
        SELECT s.*, EXISTS (SELECT 1 FROM attendance a WHERE a.session_id=s.id) attended FROM sessions s WHERE series_id=?
      SQL
      editable = sessions.select { |s| s['held_on'] >= today && s['attended'] == 0 && s['customized'] == 0 }
      techniques = @store.series_technique_ids(id)
      values = series.values_at(*SERIES_FIELDS)
      editable.each do |s|
        if wanted.include?(s['held_on'])
          @store.rows("UPDATE sessions SET #{SERIES_FIELDS.map { |f| "#{f}=?" }.join(',')}, version=version+1 WHERE id=?", *values, s['id'])
          replace_links('session_techniques', 'session_id', s['id'], techniques)
        else
          @store.delete_record('sessions', s['id'])
        end
      end
      (wanted - sessions.map { |s| s['held_on'] }).each do |date|
        @store.rows("INSERT INTO sessions(held_on,#{SERIES_FIELDS.join(',')},series_id) VALUES (?,#{(['?'] * SERIES_FIELDS.size).join(',')},?)", date, *values, id)
        replace_links('session_techniques', 'session_id', @store.db.last_insert_row_id, techniques)
      end
    end

    def remove_unattended_sessions(series_id, from)
      stale = @store.rows(<<~SQL, series_id, from).map { |r| r['id'] }
        SELECT id FROM sessions s WHERE series_id=? AND held_on>=?
        AND NOT EXISTS (SELECT 1 FROM attendance a WHERE a.session_id=s.id)
      SQL
      stale.each { |sid| @store.delete_record('sessions', sid) }
    end

    # Deletes a repeating training and its upcoming unattended sessions; sessions that already
    # happened or have attendance stay in the log.
    def delete_series(id)
      @store.find('series', id) || (raise Missing)
      remove_unattended_sessions(id, Date.today.iso8601)
      @store.rows('UPDATE sessions SET series_id=NULL WHERE series_id=?', id)
      @store.rows('DELETE FROM series_techniques WHERE series_id=?', id)
      @store.rows('DELETE FROM series WHERE id=?', id)
      '/schedule'
    end

    # --- excused absences and cancelled sessions ---

    EXCUSE_REASONS = ['Injury', 'Illness', 'Exams', 'Travel', 'Other'].freeze

    def excusal(athlete_id, id)
      athlete_id = (@store.find('excusals', id) || (raise Missing))['athlete_id'] if id
      require_athlete(athlete_id)
      starts_on, ends_on = day('starts_on', future: true), day('ends_on', future: true)
      raise InputError, 'The end date must be on or after the start date.' if ends_on < starts_on
      if (Date.iso8601(ends_on) - Date.iso8601(starts_on)).to_i > 366
        raise InputError, 'An excused period can be at most one year.'
      end
      attrs = {'starts_on'=>starts_on, 'ends_on'=>ends_on, 'reason'=>choice('reason', EXCUSE_REASONS),
               'note'=>field('note', optional: true, max: 500)}
      attrs['athlete_id'] = athlete_id unless id
      write('excusals', id, attrs)
      "/athletes/#{athlete_id}"
    end

    def cancel_session(id)
      s = @store.find('sessions', id) || (raise Missing)
      if @store.value('SELECT 1 FROM attendance WHERE session_id=?', id)
        raise InputError, 'This session has attendance. Remove the attendance before cancelling it.'
      end
      # Cancelling counts as an edit of its own, so changes to a repeating training keep it cancelled.
      @store.rows('UPDATE sessions SET cancelled=1, cancel_reason=?, customized=CASE WHEN series_id IS NULL THEN customized ELSE 1 END, version=version+1 WHERE id=?',
                  field('reason', optional: true, max: 200), id)
      "/sessions/#{s['id']}"
    end

    def restore_session(id)
      @store.find('sessions', id) || (raise Missing)
      @store.rows("UPDATE sessions SET cancelled=0, cancel_reason='', version=version+1 WHERE id=?", id)
      "/sessions/#{id}"
    end

    # Cancels every session without attendance in a date range, e.g. a holiday or exam week.
    def cancel_range
      from, to = day('starts_on', future: true), day('ends_on', future: true)
      raise InputError, 'The end date must be on or after the start date.' if to < from
      reason = field('reason', optional: true, max: 200)
      list = @store.rows(<<~SQL, from, to)
        SELECT id FROM sessions s WHERE held_on BETWEEN ? AND ? AND cancelled=0
        AND NOT EXISTS (SELECT 1 FROM attendance a WHERE a.session_id=s.id)
      SQL
      raise InputError, 'There are no sessions without attendance in those dates.' if list.empty?
      list.each do |r|
        @store.rows('UPDATE sessions SET cancelled=1, cancel_reason=?, customized=CASE WHEN series_id IS NULL THEN customized ELSE 1 END, version=version+1 WHERE id=?', reason, r['id'])
      end
      "/schedule?month=#{from[0, 7]}"
    end

    # --- terms and student fund ---

    def term(id)
      starts_on, ends_on = day('starts_on', future: true), day('ends_on', future: true)
      raise InputError, 'The end date must be on or after the start date.' if ends_on < starts_on
      overlap = @store.one('SELECT name FROM terms WHERE starts_on<=? AND ends_on>=? AND id!=?', ends_on, starts_on, id || 0)
      raise InputError, "These dates overlap #{overlap['name']}." if overlap
      write('terms', id, 'name'=>field('name', max: 60), 'starts_on'=>starts_on, 'ends_on'=>ends_on)
      '/terms'
    end

    # A university break: main sessions in it never count as missed.
    def break_period(id)
      starts_on, ends_on = day('starts_on', future: true), day('ends_on', future: true)
      raise InputError, 'The end date must be on or after the start date.' if ends_on < starts_on
      overlap = @store.one('SELECT name FROM breaks WHERE starts_on<=? AND ends_on>=? AND id!=?', ends_on, starts_on, id || 0)
      raise InputError, "These dates overlap #{overlap['name']}." if overlap
      write('breaks', id, 'name'=>field('name', max: 60), 'starts_on'=>starts_on, 'ends_on'=>ends_on)
      '/terms'
    end

    # Marks an athlete as paid or not paid for a term, one click each way. "current" is the term
    # covering today; if there is none yet, it is created (Fall: Aug–Dec, Spring: Jan–Jul).
    def toggle_fund(athlete_id, term_key)
      require_athlete(athlete_id)
      term = term_key == 'current' ? (@store.term_on || create_current_term) : (@store.find('terms', term_key.to_i) || (raise Missing))
      paid = @store.one('SELECT id FROM fund_payments WHERE athlete_id=? AND term_id=?', athlete_id, term['id'])
      if paid
        @store.rows('DELETE FROM fund_payments WHERE id=?', paid['id'])
      else
        @store.rows('INSERT INTO fund_payments(athlete_id,term_id,paid_on,amount) VALUES (?,?,?,?)', athlete_id, term['id'], Date.today.iso8601, term['fund_amount'] || 0)
      end
      field('from', optional: true) == 'profile' ? "/athletes/#{athlete_id}" : "/fund?term=#{term['id']}"
    end

    def create_current_term
      name, from, to = Store.automatic_term
      overlap = @store.one('SELECT name FROM terms WHERE starts_on<=? AND ends_on>=?', to, from)
      raise InputError, "#{overlap['name']} overlaps #{name}. Set today's term in Settings → Terms." if overlap
      @store.rows('INSERT INTO terms(name,starts_on,ends_on) VALUES (?,?,?)', name, from, to)
      @store.find('terms', @store.db.last_insert_row_id)
    end

    def session_template(id)
      attrs = training_attributes.merge('name'=>field('name', max:120))
      days = @params.fetch('weekday', []).uniq
      raise InputError, 'Choose days from the list.' unless days.all? { |d| d.match?(/\A[1-7]\z/) }
      attrs['weekdays'] = days.sort.join(',') if @params.key?('weekdays_shown')
      id = write('session_templates', id, attrs)
      replace_links('template_athletes', 'template_id', id, ids('athlete','athletes'))
      replace_links('template_techniques', 'template_id', id, ids('technique','techniques'))
      '/templates'
    end

    def training_attributes
      attrs = {'title'=>field('title', max:120), 'kind'=>choice('kind',KINDS),
               'minutes'=>number('minutes',1..1440), 'notes'=>field('notes',optional:true,max:4000)}
      attrs['club'] = field('club', optional:true, max:120) if @params.key?('club')
      attrs['start_time'] = clock_time('start_time') if @params.key?('start_time')
      attrs['leader'] = field('leader', optional:true, max:100) if @params.key?('leader')
      # Free-to-attend trainings are left out of attendance percentages. The form sends
      # optional_shown so an unticked box can be told apart from a form without the box.
      attrs['optional'] = @params.fetch('optional', []).include?('1') ? 1 : 0 if @params.key?('optional_shown')
      attrs
    end

    # Optional 24-hour start time, HH:MM.
    def clock_time(key)
      raw = field(key, optional: true, max: 5)
      raise InputError, 'Enter the start time as hours and minutes, e.g. 19:00.' unless raw.empty? || raw.match?(/\A([01]\d|2[0-3]):[0-5]\d\z/)
      raw
    end

    def replace_links(table, parent_key, parent_id, item_ids)
      Store.table!(table)
      @store.rows("DELETE FROM #{table} WHERE #{parent_key}=?", parent_id)
      item_ids.each { |item_id| @store.rows("INSERT INTO #{table} VALUES (?,?)", parent_id, item_id) }
    end

    # --- topics ---

    def technique(id)
      name = field('name',max:120)
      # Compared in Ruby because SQLite's NOCASE only folds ASCII letters.
      taken = @store.techniques.any? { |r| r['id'] != id && r['name'].downcase == name.downcase }
      raise InputError, 'This topic is already in the list.' if taken
      write('techniques',id,'name'=>name,'category'=>field('category',max:80))
      '/techniques'
    end

    def remove_observation(kind, id)
      record = @store.find(kind,id) || (raise Missing)
      @store.delete_record(kind,id)
      "/athletes/#{record['athlete_id']}"
    end

    # --- competitions ---

    def competition(id)
      members = ids('athlete','athletes')
      attrs = tournament_attributes
      id = write('competitions',id,attrs)
      # Update entries in place so divisions and weigh-ins survive editing the entry list.
      existing = @store.rows('SELECT * FROM entries WHERE competition_id=?',id).to_h { |e| [e['athlete_id'], e] }
      (existing.keys - members).each do |a|
        division_id = existing[a]['division_id']
        if division_id && !@store.matches(division_id).empty?
          raise InputError, 'An athlete you unticked is in a division with a bracket. Clear that bracket before removing them.'
        end
        @store.rows('DELETE FROM entries WHERE competition_id=? AND athlete_id=?',id,a)
      end
      members.each do |a|
        result = tournament_result("result_#{a}", attrs['event_on'])
        if existing[a]
          @store.rows('UPDATE entries SET result=? WHERE competition_id=? AND athlete_id=?',result,id,a)
        else
          @store.rows('INSERT INTO entries(competition_id,athlete_id,result) VALUES (?,?,?)',id,a,result)
        end
      end
      "/competitions/#{id}"
    end

    def tournament_attributes
      {'name'=>field('name',max:140), 'event_on'=>day('event_on',future:true), 'place'=>field('place',optional:true,max:140)}
    end

    def tournament_result(key, date)
      raw = field(key, max:100)
      result = RESULTS.find { |label| label.casecmp?(raw) } || raw
      if date > Date.today.iso8601 && !['Registered','Withdrew'].include?(result)
        raise InputError, 'Enter competition results on or after the event date.'
      end
      result
    end

    def athlete_tournament(athlete_id, edit_event_id)
      require_athlete(athlete_id)
      if edit_event_id
        event = @store.athlete_entry(edit_event_id,athlete_id) || (raise Missing)
        result = tournament_result('result',event['event_on'])
        bump_competition(edit_event_id, version)
        @store.rows('UPDATE entries SET result=? WHERE competition_id=? AND athlete_id=?',result,edit_event_id,athlete_id)
      else
        if field('competition_id') == 'new'
          attrs = tournament_attributes
          if @store.value('SELECT id FROM competitions WHERE name=? COLLATE NOCASE AND event_on=? AND place=? COLLATE NOCASE',
                          attrs['name'],attrs['event_on'],attrs['place'])
            raise InputError, 'This tournament already exists. Select it from the calendar or edit its result on the athlete profile.'
          end
          event_id = write('competitions',nil,attrs)
          date = attrs['event_on']
        else
          event_id = number('competition_id',1..MAX_ID)
          date = @store.value('SELECT event_on FROM competitions WHERE id=?',event_id)
          raise InputError, 'Choose a tournament from the calendar.' unless date
          if @store.athlete_entry(event_id,athlete_id)
            raise Conflict, 'This athlete already has an entry. Open their profile to edit the result.'
          end
          bump_competition(event_id)
        end
        result = tournament_result('result',date)
        @store.rows('INSERT INTO entries(competition_id,athlete_id,result) VALUES (?,?,?)',event_id,athlete_id,result)
      end
      "/athletes/#{athlete_id}"
    end

    def remove_entry(athlete_id, competition_id)
      @store.athlete_entry(competition_id,athlete_id) || (raise Missing)
      bump_competition(competition_id)
      @store.rows('DELETE FROM entries WHERE competition_id=? AND athlete_id=?',competition_id,athlete_id)
      "/athletes/#{athlete_id}"
    end

    # Marks a competition as changed so an open "Edit entries" form cannot overwrite this result.
    def bump_competition(id, expected = nil)
      if expected
        @store.rows('UPDATE competitions SET version=version+1 WHERE id=? AND version=?',id,expected)
        raise Conflict, 'This tournament changed. Reopen the athlete profile to edit the latest result.' unless @store.db.changes == 1
      else
        @store.rows('UPDATE competitions SET version=version+1 WHERE id=?',id)
      end
    end

    # --- promotions ---

    def promote(id)
      require_athlete(id)
      rank = @store.current_rank(id)
      raise Conflict, 'The rank has changed. Reopen the athlete profile.' unless rank['id'] == number('rank_id',1..MAX_ID)
      awarded = @params.key?('awarded_on') ? day('awarded_on') : Date.today.iso8601
      if rank['baseline'] == 1 ? awarded < rank['awarded_on'] : awarded <= rank['awarded_on']
        raise InputError, rank['baseline'] == 1 ? 'The award date cannot be before the tracking start date.' :
                                                  'The award date must be after the previous promotion.'
      end
      target = @store.progress(id,rank,upto: Date.iso8601(awarded))
      raise InputError, 'This is the highest belt tracked by the club.' unless target
      note = field('note',optional:true,max:1000)
      raise InputError, 'Enter a reason for promoting before the criteria are met.' if !target[:ready] && note.empty?
      @store.rows('INSERT INTO ranks(athlete_id,belt,stripes,awarded_on,note) VALUES (?,?,?,?,?)',id,target[:belt],target[:stripes],awarded,note)
      "/athletes/#{id}"
    end

    def undo_promotion(athlete_id, rank_id)
      require_athlete(athlete_id)
      rank = @store.current_rank(athlete_id)
      raise Conflict, 'Only the most recent promotion can be undone. Reopen the athlete profile.' unless rank['id'] == rank_id
      raise InputError, 'The starting rank cannot be undone. Edit the profile to change it.' if rank['baseline'] == 1
      @store.rows('DELETE FROM ranks WHERE id=?',rank_id)
      "/athletes/#{athlete_id}"
    end

    RULE_PATHS = 3
    RULE_ROWS = 4
    BONUS_FIELDS = %w[bonus_free bonus_competition bonus_gold bonus_silver bonus_bronze].freeze

    # Saves the promotion rule builder: for each target, up to three paths (combined with OR)
    # of up to four conditions each (combined with AND), plus the bonus point weights.
    def rules
      bonus = BONUS_FIELDS.to_h do |k|
        v = optional_number(k, 'Bonus points', 0..100, decimal: true)
        raise InputError, 'Enter a number of bonus points for each item (0 to switch it off).' if v.nil?
        [k, v]
      end
      conditions = []
      %w[stripe belt].each do |target|
        position = 0
        saved_paths = 0
        (1..RULE_PATHS).each do |form_path|
          before = conditions.size
          path = saved_paths + 1 # empty paths are skipped, so saved paths are numbered 1, 2, 3 without gaps
          (1..RULE_ROWS).each do |row|
            key = "rule_#{target}_#{form_path}_#{row}"
            metric = field("#{key}_metric", optional: true, max: 20)
            next if metric.empty?
            raise InputError, 'Choose a condition from the list.' unless METRICS.key?(metric)
            label = METRICS[metric][:label]
            value = optional_number("#{key}_value", label, 0..(METRICS[metric][:max] || 9999), decimal: true)
            raise InputError, "Enter a number for “#{label}”." if value.nil?
            conditions << [target, path, position += 1, metric, value]
          end
          saved_paths += 1 if conditions.size > before
        end
        unless conditions.any? { |c| c[0] == target }
          raise InputError, "Add at least one condition for the next #{target}, or no one would ever be ready."
        end
      end
      write('rules', 1, bonus)
      @store.rows('DELETE FROM promotion_conditions')
      conditions.each { |c| @store.rows('INSERT INTO promotion_conditions(target,path,position,metric,value) VALUES (?,?,?,?,?)', *c) }
      '/settings/rules'
    end
  end
end
