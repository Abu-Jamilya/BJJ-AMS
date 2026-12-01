# frozen_string_literal: true
require 'sqlite3'
require 'fileutils'
require 'date'
require 'time'
require 'securerandom'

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
    SCHEMA_VERSION = 3
    attr_reader :dir, :db, :backup_dir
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
            @db.execute_batch(File.read(File.join(ROOT,'app',file)))
          end
          translate_starter_techniques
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

    def rows(sql, *args)
      @db.execute(sql, args)
    end

    def one(sql, *args)
      rows(sql,*args).first
    end

    def value(sql, *args)
      @db.get_first_value(sql,args)
    end

    def current_rank(athlete_id)
      one('SELECT * FROM ranks WHERE athlete_id=? ORDER BY id DESC LIMIT 1', athlete_id)
    end

    def roster
      rows(<<~SQL)
        SELECT a.*,r.belt,r.stripes,r.awarded_on,r.baseline,
          (SELECT COUNT(*) FROM attendance t WHERE t.athlete_id=a.id) visits
        FROM athletes a JOIN ranks r ON r.id=(SELECT MAX(id) FROM ranks WHERE athlete_id=a.id)
        ORDER BY a.active DESC,a.name COLLATE NOCASE,a.id
      SQL
    end

    def sessions
      rows(<<~SQL)
        SELECT s.*,(SELECT COUNT(*) FROM attendance a WHERE a.session_id=s.id) attendees
        FROM sessions s ORDER BY held_on DESC,id DESC
      SQL
    end

    def competitions
      rows("SELECT c.*,(SELECT COUNT(*) FROM entries e WHERE e.competition_id=c.id AND e.result!='Withdrew') entrants FROM competitions c ORDER BY event_on DESC,id DESC")
    end

    def assessments(athlete_id)
      rows('SELECT a.*,t.name FROM assessments a JOIN techniques t ON t.id=a.technique_id WHERE athlete_id=? ORDER BY observed_on DESC,a.id DESC',athlete_id)
    end

    def progress(athlete_id, rank = current_rank(athlete_id))
      belt = rank['belt']
      return if belt == 'black'
      next_belt = rank['stripes'] == 4
      rules = one('SELECT * FROM rules')
      from = Date.iso8601(rank['awarded_on'])
      from += 1 if rank['baseline'] == 0
      since = from.iso8601
      visits = value('SELECT COUNT(*) FROM attendance a JOIN sessions s ON s.id=a.session_id WHERE athlete_id=? AND held_on BETWEEN ? AND ?', athlete_id,since,Date.today.iso8601)
      latest = assessments(athlete_id).select { |a| a['observed_on'] >= since }.uniq { |a| a['technique_id'] }
      skills = latest.count { |a| a['level'] >= 3 }
      prefix = next_belt ? 'belt' : 'stripe'
      v, k = rules[prefix+'_sessions'], rules[prefix+'_skills']
      {belt: next_belt ? BELTS.keys[BELTS.keys.index(belt)+1] : belt, stripes: next_belt ? 0 : rank['stripes']+1,
       since: since, visits: visits, skills: skills, goal_visits: v, goal_skills: k, ready: visits >= v && skills >= k}
    end

    def backups
      Dir.children(@backup_dir).select { |f| f.match?(/\A\d{8}T\d{12}Z-[0-9a-f]{6}-(auto|manual|safety|upgrade)\.sqlite3\z/) }.sort.reverse
    end

    def snapshot(kind, source = @db)
      stamp = Time.now.utc.strftime('%Y%m%dT%H%M%S%6NZ')
      name = "#{stamp}-#{SecureRandom.hex(3)}-#{kind}.sqlite3"
      target = File.join(@backup_dir,name)
      copy_to_file(source,target)
      backups.select { |f| f.end_with?('-auto.sqlite3') }.drop(30).each { |f| File.unlink(File.join(@backup_dir,f)) } if kind == 'auto'
      name
    end

    def restore(path)
      raise Conflict, 'Close the live database before restoring.' if @db
      raise InputError, 'File not found.' unless File.file?(path)
      raise InputError, 'Choose a backup file.' if File.identical?(path,@live_path)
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
      required = %w[athletes ranks techniques sessions attendance session_techniques assessments competitions entries rules submissions]
      required += %w[session_templates template_athletes template_techniques] if database.get_first_value('PRAGMA user_version') >= 2
      names = database.execute("SELECT name FROM sqlite_master WHERE type='table'").flatten
      raise InputError, 'The backup is missing required club tables.' unless (required - names).empty?
    end
  end
end
