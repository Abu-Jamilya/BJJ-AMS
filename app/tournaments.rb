# frozen_string_literal: true

module Club
  FORMATS = ['Gi', 'No-Gi'].freeze
  GENDERS = ['Male', 'Female'].freeze
  METHODS = ['Submission', 'Points', 'Advantages', 'Referee decision', 'Disqualification', 'Walkover'].freeze

  # Divisions (format, gender, age, belt, weight), weigh-ins and single-elimination brackets.
  # Mixed into Actions; every method runs inside its save transaction.
  module TournamentActions
    private

    def competition!(id)
      @store.find('competitions', id) || (raise Missing)
    end

    def division!(id)
      @store.find('divisions', id) || (raise Missing)
    end

    def optional_number(key, label, range, decimal: false)
      raw = field(key, optional: true, max: 10).tr(',', '.')
      return nil if raw.empty?
      pattern = decimal ? /\A\d+(?:\.\d)?\z/ : /\A\d+\z/
      value = decimal ? raw.to_f : raw.to_i
      raise InputError, "#{label} must be a number from #{range.begin} to #{range.end}." unless raw.match?(pattern) && range.cover?(value)
      value
    end

    # Creates or edits a division. A blank name is filled from its limits, e.g. "No-Gi · Male · Blue · 70–76 kg".
    def division(competition_id, id)
      competition_id = division!(id)['competition_id'] if id
      competition!(competition_id)
      belts = @params.fetch('belt', []).uniq
      raise InputError, 'Choose belts from the list.' unless (belts - BELTS.keys).empty?
      attrs = {
        'format' => @params.fetch('format', ['']).first.to_s.then { |f| f.empty? || FORMATS.include?(f) ? f : (raise InputError, 'Choose a format from the list.') },
        'gender' => @params.fetch('gender', ['']).first.to_s.then { |g| g.empty? || GENDERS.include?(g) ? g : (raise InputError, 'Choose a gender from the list.') },
        'age_min' => optional_number('age_min', 'Minimum age', 3..99), 'age_max' => optional_number('age_max', 'Maximum age', 3..99),
        'weight_min' => optional_number('weight_min', 'Minimum weight', 1..300, decimal: true),
        'weight_max' => optional_number('weight_max', 'Maximum weight', 1..300, decimal: true),
        'belts' => BELTS.keys.select { |b| belts.include?(b) }.join(',')
      }
      %w[age weight].each do |k|
        lo, hi = attrs["#{k}_min"], attrs["#{k}_max"]
        raise InputError, "The minimum #{k} must not be above the maximum." if lo && hi && lo > hi
      end
      name = field('name', optional: true, max: 120)
      old = id && division!(id)
      # A name that was generated before follows the new limits; a name the coach typed is kept.
      auto = name.empty? || (old && name == old['name'] && old['name'] == Club.division_name(old))
      attrs['name'] = auto ? Club.division_name(attrs) : name
      attrs['competition_id'] = competition_id unless id
      if id && !@store.matches(id).empty?
        raise InputError, 'This division already has a bracket. Clear the bracket before changing its limits.'
      end
      write('divisions', id, attrs)
      "/competitions/#{competition_id}"
    end

    def delete_division(id)
      d = division!(id)
      @store.rows('DELETE FROM matches WHERE division_id=?', id)
      @store.rows('UPDATE entries SET division_id=NULL WHERE division_id=?', id)
      @store.rows('DELETE FROM divisions WHERE id=?', id)
      "/competitions/#{d['competition_id']}"
    end

    # Saves weigh-in weights and division choices for every entrant of a competition.
    def save_entrants(competition_id)
      competition!(competition_id)
      valid_divisions = @store.divisions(competition_id).map { |d| d['id'] }
      @store.entrant_details(competition_id).each do |e|
        aid = e['id']
        weigh_in = measurement("weigh_in_#{aid}", "Weigh-in for #{e['name']}", 300)
        raw = field("division_#{aid}", optional: true, max: 12)
        division_id = raw.empty? ? nil : raw.to_i
        raise InputError, 'Choose a division from the list.' if division_id && !valid_divisions.include?(division_id)
        if division_id != e['division_id']
          [division_id, e['division_id']].compact.each do |d|
            next if @store.matches(d).empty?
            raise InputError, "#{e['name']} is in a division that already has a bracket. Clear that bracket before moving athletes."
          end
        end
        @store.rows('UPDATE entries SET weigh_in_kg=?, division_id=? WHERE competition_id=? AND athlete_id=?', weigh_in, division_id, competition_id, aid)
      end
      "/competitions/#{competition_id}"
    end

    # Puts every entrant without a division into the first division (by name) that fits them.
    def auto_assign(competition_id)
      competition!(competition_id)
      open = @store.divisions(competition_id).select { |d| d['matches'].zero? }
      @store.entrant_details(competition_id).each do |e|
        next if e['division_id'] || e['result'] == 'Withdrew'
        match = open.find { |d| Store.fits?(d, e) }
        @store.rows('UPDATE entries SET division_id=? WHERE competition_id=? AND athlete_id=?', match['id'], competition_id, e['id']) if match
      end
      "/competitions/#{competition_id}"
    end

    # Standard seeding order, e.g. 8 -> [1,8,4,5,2,7,3,6], so byes go to the top seeds
    # and are spread across both halves.
    def seed_positions(size)
      return [1] if size == 1
      seed_positions(size / 2).flat_map { |s| [s, size + 1 - s] }
    end

    def generate_bracket(division_id)
      d = division!(division_id)
      raise InputError, 'This division already has a bracket. Clear it first to draw again.' unless @store.matches(division_id).empty?
      entrants = @store.rows("SELECT athlete_id FROM entries WHERE division_id=? AND result!='Withdrew'", division_id).map { |r| r['athlete_id'] }
      raise InputError, 'A bracket needs at least two athletes in the division.' if entrants.size < 2
      size = 1
      size *= 2 while size < entrants.size
      seeds = entrants.shuffle # random draw
      order = seed_positions(size).map { |pos| seeds[pos - 1] }
      rounds = Math.log2(size).to_i
      (1..rounds).each do |round|
        (size >> round).times do |slot|
          a1, a2 = round == 1 ? order[slot * 2, 2] : [nil, nil]
          @store.rows('INSERT INTO matches(division_id,round,slot,athlete1_id,athlete2_id) VALUES (?,?,?,?,?)', division_id, round, slot, a1, a2)
        end
      end
      # A bye sends the athlete straight to the next round.
      @store.rows('SELECT * FROM matches WHERE division_id=? AND round=1', division_id).each do |m|
        lone = m['athlete1_id'] || m['athlete2_id']
        next if m['athlete1_id'] && m['athlete2_id']
        @store.rows("UPDATE matches SET winner_id=?, method='Bye' WHERE id=?", lone, m['id'])
        advance(@store.find('matches', m['id']), lone)
      end
      "/divisions/#{division_id}"
    end

    def clear_bracket(division_id)
      d = division!(division_id)
      @store.rows('DELETE FROM matches WHERE division_id=?', division_id)
      @store.rows("UPDATE entries SET result='Registered' WHERE division_id=? AND result IN ('Gold','Silver','Bronze','Competed')", division_id)
      "/divisions/#{d['id']}"
    end

    def next_match(m)
      @store.one('SELECT * FROM matches WHERE division_id=? AND round=? AND slot=?', m['division_id'], m['round'] + 1, m['slot'] / 2)
    end

    def advance(m, athlete_id)
      nxt = next_match(m)
      return unless nxt
      column = m['slot'].even? ? 'athlete1_id' : 'athlete2_id'
      @store.rows("UPDATE matches SET #{column}=? WHERE id=?", athlete_id, nxt['id'])
    end

    # Records or clears the winner of one match, then updates the following match and medals.
    def record_match(match_id)
      m = @store.find('matches', match_id) || (raise Missing)
      d = division!(m['division_id'])
      if competition!(d['competition_id'])['event_on'] > Date.today.iso8601
        raise InputError, 'Record match results on or after the competition day.'
      end
      raise InputError, 'This match is a bye.' if m['method'] == 'Bye'
      nxt = next_match(m)
      if nxt && nxt['winner_id']
        raise InputError, 'The next match already has a result. Clear that result first.'
      end
      winner = field('winner', optional: true, max: 12)
      if winner.empty?
        @store.rows("UPDATE matches SET winner_id=NULL, method='' WHERE id=?", match_id)
        advance(m, nil)
      else
        raise InputError, 'Both athletes must be known before recording this match.' unless m['athlete1_id'] && m['athlete2_id']
        winner_id = winner.to_i
        raise InputError, 'Choose one of the two athletes as the winner.' unless [m['athlete1_id'], m['athlete2_id']].include?(winner_id)
        @store.rows('UPDATE matches SET winner_id=?, method=? WHERE id=?', winner_id, choice('method', METHODS), match_id)
        advance(m, winner_id)
      end
      update_placings(m['division_id'])
      "/divisions/#{m['division_id']}"
    end

    # Gold and silver from the final, bronze for both semi-final losers, "Competed" for the rest.
    def update_placings(division_id)
      list = @store.rows('SELECT * FROM matches WHERE division_id=? ORDER BY round DESC, slot', division_id)
      final = list.first
      athletes = @store.rows("SELECT athlete_id FROM entries WHERE division_id=? AND result!='Withdrew'", division_id).map { |r| r['athlete_id'] }
      results = athletes.to_h { |a| [a, final && final['winner_id'] ? 'Competed' : 'Registered'] }
      if final && final['winner_id']
        loser = ->(m) { ([m['athlete1_id'], m['athlete2_id']] - [m['winner_id']]).compact.first }
        results[final['winner_id']] = 'Gold'
        results[loser[final]] = 'Silver' if loser[final]
        list.select { |m| m['round'] == final['round'] - 1 && m['winner_id'] && m['method'] != 'Bye' }
            .each { |m| results[loser[m]] = 'Bronze' if loser[m] }
      end
      results.each { |a, r| @store.rows('UPDATE entries SET result=? WHERE division_id=? AND athlete_id=?', r, division_id, a) }
    end
  end

  # "No-Gi · Male · 18–29 yrs · Blue/Purple · 70–76 kg"
  def self.division_name(d)
    range = lambda do |lo, hi, unit|
      fmt = ->(v) { v.is_a?(Float) ? format('%g', v) : v.to_s }
      if lo && hi then "#{fmt[lo]}–#{fmt[hi]} #{unit}"
      elsif hi then "up to #{fmt[hi]} #{unit}"
      elsif lo then "#{fmt[lo]}+ #{unit}"
      end
    end
    belts = d['belts'].to_s.split(',').map { |b| BELTS[b] }.join('/')
    parts = [d['format'], d['gender'], range[d['age_min'], d['age_max'], 'yrs'], belts, range[d['weight_min'], d['weight_max'], 'kg']]
    name = parts.compact.reject(&:empty?).join(' · ')
    name.empty? ? 'Open division' : name
  end
end
