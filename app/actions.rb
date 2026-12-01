# frozen_string_literal: true
require_relative 'store'

module Club
  class Actions
    def initialize(store, params)
      @s, @p = store, params
    end

    def save(path)
      token = field('submission', max: 64)
      raise InputError, 'Reopen the form and try again.' unless token.match?(/\A[0-9a-f]{32}\z/)
      previous = @s.value('SELECT location FROM submissions WHERE token=?',token)
      return previous if previous
      location = nil
      @s.db.transaction(:immediate) do
        location = dispatch(path)
        @s.rows('INSERT INTO submissions VALUES (?,?)',token,location)
      end
      location
    end

    private

    def dispatch(path)
      case path
      when %r{\A/athletes/(new|\d+/edit)\z} then athlete(edit_id($1))
      when %r{\A/sessions/(new|\d+/edit)\z} then session(edit_id($1))
      when %r{\A/templates/(new|\d+/edit)\z} then session_template(edit_id($1))
      when %r{\A/templates/(\d+)/use\z}
        raise Missing unless @s.value('SELECT id FROM session_templates WHERE id=?',$1.to_i)
        session(nil)
      when %r{\A/competitions/(new|\d+/edit)\z} then competition(edit_id($1))
      when %r{\A/athletes/(\d+)/assess\z} then assess($1.to_i)
      when %r{\A/athletes/(\d+)/tournaments/(new|\d+/edit)\z} then athlete_tournament($1.to_i,edit_id($2))
      when %r{\A/athletes/(\d+)/promote\z} then promote($1.to_i)
      when '/techniques/new' then technique
      when '/settings/rules' then rules
      else raise Missing
      end
    end

    def edit_id(segment)
      segment == 'new' ? nil : segment.to_i
    end

    def field(key, max: 200, optional: false)
      v = @p.fetch(key,[]).first.to_s.strip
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
      raw = @p.fetch(key,[]).uniq
      valid = @s.rows("SELECT id FROM #{table}").map { |r| r['id'].to_s }
      raise InputError, 'One of the selected items is no longer available.' unless (raw-valid).empty?
      raw.map(&:to_i)
    end

    def write(table, id, attrs)
      cols = attrs.keys
      if id
        version = number('version',1..2_147_483_647)
        @s.rows("UPDATE #{table} SET #{cols.map { |c| c+'=?' }.join(',')},version=version+1 WHERE id=? AND version=?", *attrs.values,id,version)
        raise Conflict, 'This record changed in another window. Reopen it before editing.' unless @s.db.changes == 1
        id
      else
        @s.rows("INSERT INTO #{table}(#{cols.join(',')}) VALUES (#{(['?']*cols.size).join(',')})",*attrs.values)
        @s.db.last_insert_row_id
      end
    end

    def athlete(id)
      creating = id.nil?
      attrs = {'name'=>field('name',max:100),'team_group'=>field('team_group',optional:true,max:80),
        'notes'=>field('notes',optional:true,max:4000),'active'=>number('active',0..1)}
      attrs['club'] = field('club', optional:true, max:120) if @p.key?('club')
      attrs['weight_kg'] = measurement('weight_kg', 'Weight (kg)', 1000) if @p.key?('weight_kg')
      attrs['height_cm'] = measurement('height_cm', 'Height (cm)', 300) if @p.key?('height_cm')
      id = write('athletes',id,attrs)
      if creating || @p.key?('belt')
        belt = choice('belt',BELTS.keys)
        stripe = number('stripes',0..4)
        since = day('awarded_on')
        if creating
          @s.rows('INSERT INTO ranks(athlete_id,belt,stripes,awarded_on,baseline) VALUES (?,?,?,?,1)',id,belt,stripe,since)
        else
          rank = @s.current_rank(id)
          raise Conflict, 'A promotion has already been recorded. Reopen the profile.' unless rank['baseline'] == 1
          @s.rows('UPDATE ranks SET belt=?,stripes=?,awarded_on=? WHERE id=?',belt,stripe,since,rank['id'])
        end
      end
      "/athletes/#{id}"
    end

    def session(id)
      id = write('sessions', id, training_attributes.merge('held_on'=>day('held_on')))
      replace_links('attendance', 'session_id', id, ids('athlete','athletes'))
      replace_links('session_techniques', 'session_id', id, ids('technique','techniques'))
      "/sessions/#{id}"
    end

    def session_template(id)
      attrs = training_attributes.merge('name'=>field('name', max:120))
      id = write('session_templates', id, attrs)
      replace_links('template_athletes', 'template_id', id, ids('athlete','athletes'))
      replace_links('template_techniques', 'template_id', id, ids('technique','techniques'))
      '/templates'
    end

    def training_attributes
      attrs = {'title'=>field('title', max:120), 'kind'=>choice('kind',KINDS),
               'minutes'=>number('minutes',1..1440), 'notes'=>field('notes',optional:true,max:4000)}
      attrs['club'] = field('club', optional:true, max:120) if @p.key?('club')
      attrs
    end

    def replace_links(table, parent_key, parent_id, item_ids)
      @s.rows("DELETE FROM #{table} WHERE #{parent_key}=?", parent_id)
      item_ids.each { |item_id| @s.rows("INSERT INTO #{table} VALUES (?,?)", parent_id, item_id) }
    end

    def competition(id)
      members = ids('athlete','athletes')
      attrs = tournament_attributes
      id = write('competitions',id,attrs)
      @s.rows('DELETE FROM entries WHERE competition_id=?',id)
      members.each do |a|
        result = tournament_result("result_#{a}", attrs['event_on'])
        @s.rows('INSERT INTO entries VALUES (?,?,?)',id,a,result)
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
        event = @s.one('SELECT c.* FROM competitions c JOIN entries e ON e.competition_id=c.id WHERE c.id=? AND e.athlete_id=?',
                       edit_event_id,athlete_id)
        raise Missing unless event
        result = tournament_result('result',event['event_on'])
        @s.rows('UPDATE competitions SET version=version+1 WHERE id=? AND version=?',edit_event_id,number('version',1..2_147_483_647))
        raise Conflict, 'This tournament changed. Reopen the athlete profile to edit the latest result.' unless @s.db.changes == 1
        @s.rows('UPDATE entries SET result=? WHERE competition_id=? AND athlete_id=?',result,edit_event_id,athlete_id)
      else
        if field('competition_id') == 'new'
          attrs = tournament_attributes
          if @s.value('SELECT id FROM competitions WHERE name=? COLLATE NOCASE AND event_on=? AND place=? COLLATE NOCASE',
                      attrs['name'],attrs['event_on'],attrs['place'])
            raise InputError, 'This tournament already exists. Select it from the calendar or edit its result on the athlete profile.'
          end
          event_id = write('competitions',nil,attrs)
          date = attrs['event_on']
        else
          event_id = number('competition_id',1..2_147_483_647)
          date = @s.value('SELECT event_on FROM competitions WHERE id=?',event_id)
          raise InputError, 'Choose a tournament from the calendar.' unless date
          if @s.value('SELECT 1 FROM entries WHERE competition_id=? AND athlete_id=?',event_id,athlete_id)
            raise Conflict, 'This athlete already has an entry. Open their profile to edit the result.'
          end
          @s.rows('UPDATE competitions SET version=version+1 WHERE id=?',event_id)
        end
        result = tournament_result('result',date)
        @s.rows('INSERT INTO entries(competition_id,athlete_id,result) VALUES (?,?,?)',event_id,athlete_id,result)
      end
      "/athletes/#{athlete_id}"
    end

    def require_athlete(id)
      raise Missing unless @s.value('SELECT id FROM athletes WHERE id=?',id)
    end

    def assess(id)
      require_athlete(id)
      tid = number('technique_id',1..2_147_483_647)
      raise InputError, 'Select a technique.' unless @s.value('SELECT id FROM techniques WHERE id=?',tid)
      @s.rows('INSERT INTO assessments(athlete_id,technique_id,observed_on,level,note) VALUES (?,?,?,?,?)',
        id,tid,day('observed_on'),number('level',1..4),field('note',optional:true,max:1000))
      "/athletes/#{id}"
    end

    def promote(id)
      require_athlete(id)
      rank = @s.current_rank(id)
      raise Conflict, 'The rank has changed. Reopen the athlete profile.' unless rank['id'] == number('rank_id',1..2_147_483_647)
      target = @s.progress(id,rank)
      raise InputError, 'This is the highest belt tracked by the club.' unless target
      raise InputError, 'A promotion has already been recorded today.' if rank['baseline'] == 0 && rank['awarded_on'] == Date.today.iso8601
      note = field('note',optional:true,max:1000)
      raise InputError, 'Enter a reason for promoting before the criteria are met.' if !target[:ready] && note.empty?
      @s.rows('INSERT INTO ranks(athlete_id,belt,stripes,awarded_on,note) VALUES (?,?,?,?,?)',id,target[:belt],target[:stripes],Date.today.iso8601,note)
      "/athletes/#{id}"
    end

    def technique
      name = field('name',max:120)
      raise InputError, 'This technique is already in the library.' if @s.rows('SELECT name FROM techniques').any? { |r| r['name'].downcase == name.downcase }
      @s.rows('INSERT INTO techniques(name,category) VALUES (?,?)',name,field('category',max:80))
      '/techniques'
    end

    def rules
      attrs = %w[stripe_sessions stripe_skills belt_sessions belt_skills].to_h { |k| [k,number(k,1..999)] }
      write('rules',1,attrs)
      '/settings'
    end
  end
end
