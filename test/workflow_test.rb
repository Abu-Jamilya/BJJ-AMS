# frozen_string_literal: true
require 'minitest/autorun'
require 'tmpdir'
require 'stringio'
require 'uri'
require_relative '../app/web'

class WorkflowTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir('nu-ams-test-')
    open_club
    @today = Date.today.iso8601
  end

  def teardown
    @s.close
    FileUtils.remove_entry(@dir)
  end

  def open_club
    @s = Club::Store.new(@dir)
    @web = Club::Web.new(@s,4781)
    @config = WEBrick::Config::HTTP
  end

  # Real WEBrick request parsing and responses, with a stream in place of a TCP port.
  def http(method,path,params={},host:'127.0.0.1:4781',ip:'127.0.0.1',cookie:nil,web:@web)
    body = URI.encode_www_form(params)
    wire = "#{method} #{path} HTTP/1.1\r\nHost: #{host}\r\n"
    wire += "Cookie: #{cookie}\r\n" if cookie
    wire += "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.bytesize}\r\n" if method=='POST'
    req = WEBrick::HTTPRequest.new(@config)
    req.parse(StringIO.new(wire+"\r\n"+body))
    req.instance_variable_set(:@peeraddr, ['AF_INET', 50000, ip, ip]) # sender address
    res = WEBrick::HTTPResponse.new(@config)
    web.call(req,res)
    res
  end

  def page(path)
    res=http('GET',path)
    assert_equal 200,res.status,path
    res.body
  end

  def form(path)
    page(path).scan(/<input type="hidden" name="([^"]+)" value="([^"]+)"/).to_h
  end

  def save(path, data, status = 303)
    res=http('POST',path,form(path).merge(data))
    assert_equal status,res.status,"#{path}: #{res.body[/role=\"alert\"[^>]*>(.*?)</m,1].to_s.strip}"
    res
  end

  def add_athlete(belt='blue',stripes=2)
    res=save('/athletes/new',{'name'=>'Айдар & Тимур','active'=>1,'belt'=>belt,'stripes'=>stripes,'awarded_on'=>@today})
    assert_equal '/athletes/1?saved=1',res['Location']
  end

  def add_session
    save('/sessions/new',{'title'=>'Вечерняя группа','held_on'=>@today,'minutes'=>75,'kind'=>'No-Gi','athlete'=>[1],'technique'=>[1,2]})
  end

  BONUS = {'bonus_free'=>1,'bonus_competition'=>3,'bonus_gold'=>5,'bonus_silver'=>3,'bonus_bronze'=>2}.freeze

  def easy_rules
    save('/settings/rules',BONUS.merge('rule_stripe_1_1_metric'=>'main_sessions','rule_stripe_1_1_value'=>1,
                                'rule_belt_1_1_metric'=>'main_sessions','rule_belt_1_1_value'=>1))
  end

  def restore_copy(path)
    @s.close
    recovery = Club::Store.new(@dir, recovery: true)
    recovery.restore(path)
  ensure
    recovery.close if recovery
    open_club
  end

  def test_roster_to_promotion_and_tournament
    assert_includes page('/'),'No sessions logged yet'
    add_athlete
    add_session
    save('/techniques/new',{'name'=>'Баланс','category'=>'Контроль'})
    assert_includes page('/techniques'),'Баланс'
    assert_includes page('/sessions/1'),'Айдар &amp; Тимур'
    assert_includes page('/athletes/1'),'Takedowns','session topics appear on the profile'
    refute @s.progress(1)[:ready],'the default goal is 12 sessions'
    easy_rules
    assert_equal 1,@s.progress(1)[:visits]
    assert @s.progress(1)[:ready],'attendance alone decides readiness'
    refute_includes page('/athletes/1'),'assess'
    assert_includes page('/athletes/1'),'Ready for review'
    save('/athletes/1/promote',{})
    assert_equal 3,@s.current_rank(1)['stripes']
    assert_equal 0,@s.progress(1)[:visits]
    save('/competitions/new',{'name'=>'Открытый турнир','event_on'=>@today,'place'=>'Астана','athlete'=>[1],'result_1'=>'Registered'})
    save('/competitions/1/edit',{'name'=>'Открытый турнир','event_on'=>@today,'place'=>'Астана','athlete'=>[1],'result_1'=>'Bronze'})
    assert_includes page('/competitions/1'),'Bronze'
    assert_includes page('/athletes/1'),'Bronze'
    @s.close
    open_club
    %w[/ /athletes /sessions /techniques /competitions /settings /athletes/1 /sessions/1 /competitions/1 /athletes/1/edit].each { |p| page(p) }
    assert_equal 'blue',@s.current_rank(1)['belt']
    assert_equal 1,@s.value('SELECT COUNT(*) FROM attendance')
  end

  def test_resume_existing_belt_and_require_coach_confirmation
    add_athlete('purple',4)
    p=@s.progress(1)
    assert_equal ['brown',0],[p[:belt],p[:stripes]]
    save('/athletes/1/promote',{},422)
    assert_equal 1,@s.value('SELECT COUNT(*) FROM ranks')
    save('/athletes/1/promote',{'note'=>'Решение тренера по результатам наблюдений'})
    assert_equal ['brown',0],@s.current_rank(1).values_at('belt','stripes')
    save('/athletes/1/promote',{'note'=>'Повтор'},422)
  end

  def test_retry_stale_edit_and_revised_attendance
    add_athlete
    old_form = form('/athletes/1/edit')
    add_session
    save('/sessions/1/edit',{'title'=>'Исправлено','held_on'=>@today,'minutes'=>60,'kind'=>'Gi','technique'=>[1]})
    assert_equal 0,@s.value('SELECT COUNT(*) FROM attendance')
    assert_equal 0,@s.progress(1)[:visits]
    params = {'name'=>'Новый профиль','active'=>0}
    save('/athletes/1/edit',params)
    assert_equal 409,http('POST','/athletes/1/edit',old_form.merge(params)).status
    f=form('/sessions/new').merge('title'=>'Дневная группа','held_on'=>@today,'minutes'=>50,'kind'=>'Gi')
    2.times { assert_equal 303,http('POST','/sessions/new',f).status }
    assert_equal 2,@s.value('SELECT COUNT(*) FROM sessions')
    save('/sessions/new',{'title'=>'Неверная дата','held_on'=>'wrong','minutes'=>50,'kind'=>'Gi'},422)
    assert_equal 2,@s.value('SELECT COUNT(*) FROM sessions')
  end

  def test_snapshot_download_restore_and_invalid_file
    add_athlete
    assert_equal 1,@s.backups.size
    assert_equal 303,http('POST','/settings/backup',form('/settings')).status
    copy=@s.backups.find { |f| f.end_with?('-manual.sqlite3') }
    assert_equal File.binread(File.join(@s.backup_dir,copy)),page('/backups/'+copy)
    add_session
    @s.close
    open_club
    safe=restore_copy(File.join(@s.backup_dir,copy))
    assert_equal 0,@s.value('SELECT COUNT(*) FROM sessions')
    assert_equal 1,@s.value('SELECT COUNT(*) FROM athletes')
    assert @s.backups.include?(File.basename(safe))
    restore_copy(safe)
    assert_equal 1,@s.value('SELECT COUNT(*) FROM sessions')
    wrong=File.join(@dir,'wrong.sqlite3')
    SQLite3::Database.new(wrong).close
    assert_raises(Club::InputError) { restore_copy(wrong) }
    assert_equal 1,@s.value('SELECT COUNT(*) FROM sessions')
    assert_raises(Club::Conflict) { Club::Store.new(@dir) }
  end

  def test_restore_after_loss_or_damage_of_the_working_database
    add_athlete
    source = File.join(@s.backup_dir,@s.backups.first)
    live = File.join(@dir,'club.sqlite3')
    @s.close
    File.binwrite(live,'damaged test database')
    preserved = restore_copy(source)
    assert_equal 'damaged test database',File.binread(File.join(preserved,'club.sqlite3'))
    assert_equal 1,@s.value('SELECT COUNT(*) FROM athletes')
    @s.close
    File.unlink(live)
    assert_nil restore_copy(source)
    assert_equal 1,@s.value('SELECT COUNT(*) FROM athletes')
  end

  def test_boundaries_and_transaction_rollback
    assert_equal 403,http('GET','/',{},host:'elsewhere.test:4781').status
    assert_equal 403,http('POST','/athletes/new',{'name'=>'Test'}).status
    assert_equal 404,http('GET','/athletes/999').status
    assert_equal 422,save('/athletes/new',{'name'=>'Тест','active'=>1,'belt'=>'white','stripes'=>4,'awarded_on'=>'3000-01-01'},422).status
    assert_equal 0,@s.value('SELECT COUNT(*) FROM athletes')
    add_athlete('black',0)
    assert_nil @s.progress(1)
    response=save('/competitions/new',{'name'=>'Competition','event_on'=>(Date.today+2).iso8601,'athlete'=>[1],'result_1'=>'Gold'},422)
    assert_includes response.body,'Enter competition results'
    assert_equal 0,@s.value('SELECT COUNT(*) FROM competitions')
    response=save('/techniques/new',{'name'=>'arm SUBMISSIONS','category'=>'Контроль'},422)
    assert_includes response.body,'already in the list'
  end

  def test_templates_prepare_independent_sessions_and_keep_attendance_explicit
    save('/athletes/new',{'name'=>'Дана','club'=>'NU Youth','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today})
    assert_includes page('/athletes/1'),'NU Youth'
    assert_includes page('/athletes'),'NU Youth'
    assert_includes page('/sessions/new'),'Choose a template'
    assert_includes page('/templates'),'Open Mat'
    data = {'name'=>'По вторникам','title'=>'Работа в гарде','club'=>'NU & Friends','kind'=>'No-Gi',
            'minutes'=>80,'notes'=>'Две группы','athlete'=>[1],'technique'=>[1,2]}
    save('/templates/new',data)
    id = @s.value('SELECT id FROM session_templates WHERE name=?','По вторникам')
    use = "/templates/#{id}/use"
    edit = "/templates/#{id}/edit"
    assert_equal 0,@s.value('SELECT COUNT(*) FROM sessions')
    assert_includes page('/templates'),'Дана'
    html = page(use)
    assert_includes html,'value="NU &amp; Friends"'
    assert_includes html,'Usual athlete'
    assert_match(/name="held_on"[^>]+value="#{@today}"/, html)
    refute_match(/name="athlete"[^>]+checked/, html)
    assert_match(/name="technique" value="1" checked/, html)
    invalid = save(use,{'title'=>'Изменённая тема','kind'=>'No-Gi','minutes'=>0,'held_on'=>@today},422)
    assert_includes invalid.body,'Изменённая тема'
    refute_match(/name="technique"[^>]+checked/,invalid.body)
    refute_match(/name="athlete"[^>]+checked/,invalid.body)

    save(use,data.merge('held_on'=>@today,'athlete'=>[],'title'=>'Утренняя группа','technique'=>[2]))
    assert_equal 0,@s.value('SELECT COUNT(*) FROM attendance')
    save(use,data.merge('held_on'=>@today))
    assert_equal 1,@s.value('SELECT COUNT(*) FROM attendance')
    assert_includes page('/sessions/2'),'NU &amp; Friends'
    save(edit,data.merge('club'=>'Другой клуб','minutes'=>45,'athlete'=>[],'technique'=>[]))
    @s.close
    open_club
    assert_includes page(use),'Другой клуб'
    refute_includes page(use),'Usual athlete'
    assert_includes page('/sessions/1'),'Утренняя группа'
    assert_equal ['NU & Friends',80], @s.one('SELECT * FROM sessions WHERE id=2').values_at('club','minutes')
    assert_equal [2], @s.rows('SELECT technique_id FROM session_techniques WHERE session_id=1').map { |r| r['technique_id'] }
    assert_equal 404,http('GET','/templates/98765/use').status
  end

  def test_upgrade_and_restore_of_an_original_journal
    Dir.mktmpdir('nu-ams-original-') do |dir|
      path = File.join(dir,'club.sqlite3')
      original = SQLite3::Database.new(path)
      original.execute_batch(File.read(File.join(Club::ROOT,'app','schema.sql')))
      original.execute("INSERT INTO athletes(name) VALUES ('Али')")
      original.execute("INSERT INTO ranks(athlete_id,belt,stripes,awarded_on,baseline) VALUES (1,'blue',2,?,1)",[@today])
      original.execute("INSERT INTO sessions(title,kind,minutes,held_on) VALUES ('Архивная тренировка','Gi',60,?)",[@today])
      original.execute('INSERT INTO attendance VALUES (1,1)')
      original.close
      upgraded = Club::Store.new(dir)
      begin
        assert_equal Club::Store::SCHEMA_VERSION,upgraded.value('PRAGMA user_version')
        assert_equal ['Али','blue',2,1,''],upgraded.roster.first.values_at('name','belt','stripes','visits','club')
        assert_equal 4,upgraded.value('SELECT COUNT(*) FROM session_templates')
        assert_equal 1,upgraded.backups.size
        before_upgrade = File.join(upgraded.backup_dir,upgraded.backups.first)
        assert before_upgrade.end_with?('-upgrade.sqlite3')
      ensure
        upgraded.close
      end
      assert File.file?(before_upgrade)
      old_copy = SQLite3::Database.new(before_upgrade,readonly:true)
      assert_equal 1,old_copy.get_first_value('PRAGMA user_version')
      old_copy.close
      restore_copy(before_upgrade)
      assert_equal Club::Store::SCHEMA_VERSION,@s.value('PRAGMA user_version')
      assert_equal 1,@s.value('SELECT COUNT(*) FROM attendance')
      assert_includes page('/sessions/1'),'Архивная тренировка'
      assert_includes page('/templates'),'Open Mat'
    end
  end

  def test_athlete_measurements_round_trip_validation_and_clearing
    profile = {'name'=>'Dana', 'active'=>1, 'belt'=>'white', 'stripes'=>0, 'awarded_on'=>@today}
    save('/athletes/new', profile.merge('weight_kg'=>'68,5', 'height_cm'=>'172'))
    assert_includes page('/athletes/1'), '68.5 kg'
    assert_includes page('/athletes/1'), '172 cm'
    assert_includes page('/athletes/1/edit'), 'name="height_cm"'
    edits = {'name'=>'Dana', 'active'=>1}
    save('/athletes/1/edit',edits.merge('weight_kg'=>'-1','height_cm'=>'171'),422)
    save('/athletes/1/edit',edits.merge('weight_kg'=>'70','height_cm'=>'not a number'),422)
    assert_equal [68.5,172.0],@s.one('SELECT * FROM athletes WHERE id=1').values_at('weight_kg','height_cm')
    save('/athletes/1/edit',edits.merge('weight_kg'=>'70.1','height_cm'=>'172.5'))
    save('/athletes/1/edit',edits)
    snapshot = File.join(@s.backup_dir,@s.backups.first)
    @s.close
    open_club
    assert_includes page('/athletes/1'), '70.1 kg'
    save('/athletes/1/edit',edits.merge('weight_kg'=>'','height_cm'=>''))
    assert_equal [nil,nil],@s.one('SELECT * FROM athletes WHERE id=1').values_at('weight_kg','height_cm')
    restore_copy(snapshot)
    assert_includes page('/athletes/1'), '172.5 cm'
  end

  def test_previous_template_version_translates_system_data_and_preserves_custom_records
    path = File.join(@dir,'previous.sqlite3')
    old = SQLite3::Database.new(path)
    %w[schema.sql schema_v2.sql].each { |name| old.execute_batch(File.read(File.join(Club::ROOT,'app',name))) }
    old.execute("INSERT INTO athletes(name,notes,club) VALUES ('Дана','Моя заметка','NU')")
    old.execute("INSERT INTO sessions(title,held_on,kind,minutes) VALUES ('Моя тренировка',?,'ОФП',70)",[@today])
    old.execute("INSERT INTO competitions(name,event_on) VALUES ('NU Open',?)",[@today])
    old.execute("INSERT INTO entries VALUES (1,1,'Серебро')")
    old.execute("INSERT INTO techniques(name,category) VALUES ('Side control','My category')")
    old.execute("UPDATE session_templates SET name='Мой шаблон' WHERE id=1")
    old.execute('INSERT INTO template_techniques VALUES (1,1)')
    old.close
    restore_copy(path)
    assert_equal ['Дана','Моя заметка',nil,nil],@s.one('SELECT * FROM athletes WHERE id=1').values_at('name','notes','weight_kg','height_cm')
    assert_equal ['Моя тренировка','Conditioning'],@s.one('SELECT * FROM sessions').values_at('title','kind')
    assert_equal 'Silver',@s.value('SELECT result FROM entries')
    # Version 6 replaces all templates with the club's three weekly trainings.
    assert_equal ['No-Gi open session · Sunday','No-Gi training · evening','No-Gi training · morning','Open mat'],@s.templates.map { |t| t['name'] }.sort
    assert_equal 0,@s.value('SELECT COUNT(*) FROM template_techniques')
    # The coach's own technique survives even though it shares a starter's name.
    assert_equal 'My category',@s.value("SELECT category FROM techniques WHERE name='Side control'")
    assert_equal ['Side control (club starter 1)','Control'],@s.one('SELECT * FROM techniques WHERE id=1').values_at('name','category')
    refute @s.value("SELECT 1 FROM techniques WHERE name='Pin escape'"),'unused starters are removed'
    assert @s.value("SELECT 1 FROM techniques WHERE name='Arm submissions'")
  end

  def test_built_in_pages_are_in_english
    %w[/ /athletes /sessions /templates /techniques /competitions /settings /templates/1/edit
       /templates/2/use /athletes/new /sessions/new /templates/new /techniques/new /competitions/new].each do |path|
      html = page(path)
      assert_includes html, 'lang="en"'
      refute_match(/[а-яё]/i,html, path)
    end
    view = Club::Page.new(@s,'/','test')
    assert_equal '1 session',view.amount(1,%w[session sessions])
    assert_equal '21 sessions',view.amount(21,%w[session sessions])
  end

  def test_tournament_results_round_trip_between_profiles_and_team_calendar
    add_athlete
    save('/athletes/new',{'name'=>'Dana','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today})
    add = '/athletes/1/tournaments/new'
    edit = '/athletes/1/tournaments/1/edit'
    assert_includes page('/athletes/1'), %(href="#{add}")
    data = {'competition_id'=>'new','name'=>'City Open','event_on'=>@today,'place'=>'Astana','result'=>'silver'}
    submission = form(add).merge(data)
    2.times { assert_equal '/athletes/1?saved=1',http('POST',add,submission)['Location'] }
    assert_equal 1,@s.value('SELECT COUNT(*) FROM competitions')
    assert_includes page('/athletes/1'),'Silver'
    assert_includes page('/athletes/1'),'Astana'
    assert_includes page('/athletes/1'),%(href="#{edit}")
    assert_includes page('/competitions/1'),'Silver'
    assert_includes page('/athletes/2/tournaments/new'),'City Open'

    team_form = form('/competitions/1/edit')
    save('/athletes/2/tournaments/new',{'competition_id'=>1,'result'=>'Competed'})
    stale_team = team_form.merge('name'=>'City Open','event_on'=>@today,'athlete'=>[1],'result_1'=>'Gold')
    assert_equal 409,http('POST','/competitions/1/edit',stale_team).status
    assert_equal 2,@s.value('SELECT COUNT(*) FROM entries')
    edit_form = form(edit)
    save(edit,{'result'=>'5th place'})
    assert_equal 409,http('POST',edit,edit_form.merge('result'=>'Bronze')).status
    assert_includes page('/competitions/1/edit'),'value="5th place"'
    save('/competitions/1/edit',{'name'=>'City Open','event_on'=>@today,'place'=>'Astana','athlete'=>[1,2],'result_1'=>'5th place','result_2'=>'Gold'})
    @s.close
    open_club
    assert_includes page('/athletes/1'),'5th place'
    assert_includes page('/athletes/2'),'Gold'
    assert_equal 1,@s.value('SELECT COUNT(*) FROM competitions')
  end

  def test_athlete_tournament_validation_preserves_the_journal
    add_athlete
    add = '/athletes/1/tournaments/new'
    event = {'competition_id'=>'new','name'=>'Winter Open','event_on'=>(Date.today+2).iso8601,'result'=>'Gold'}
    response = save(add,event,422)
    assert_includes response.body,'Winter Open'
    assert_equal 0,@s.value('SELECT COUNT(*) FROM competitions')
    save(add,event.merge('result'=>'Registered'))
    save(add,{'competition_id'=>1,'result'=>'Competed'},409)
    save(add,event.merge('result'=>'Registered'),422)
    save(add,{'competition_id'=>999,'result'=>'Bronze'},422)
    save('/athletes/1/tournaments/1/edit',{'result'=>'Gold'},422)
    assert_includes page('/athletes/1'),'Registered'
    assert_equal 1,@s.value('SELECT COUNT(*) FROM entries')
    assert_equal 1,@s.value('SELECT COUNT(*) FROM competitions')
    assert_equal 404,http('GET','/athletes/1/tournaments/999/edit').status
  end

  # --- deleting, correcting and backdating records ---

  def test_delete_athlete_removes_their_history_and_keeps_a_backup
    add_athlete
    add_session
    save('/competitions/new',{'name'=>'Cup','event_on'=>@today,'athlete'=>[1],'result_1'=>'Gold'})
    confirm = page('/athletes/1/delete')
    assert_includes confirm,'1 attendance records'
    assert_includes confirm,'1 tournament results'
    res = save('/athletes/1/delete',{})
    assert_equal '/athletes?saved=deleted',res['Location']
    %w[athletes ranks attendance assessments entries measurements].each do |table|
      assert_equal 0,@s.value("SELECT COUNT(*) FROM #{table}"),table
    end
    assert_equal 1,@s.value('SELECT COUNT(*) FROM sessions'),'the session itself stays'
    assert_equal 1,@s.backups.count { |f| f.end_with?('-delete.sqlite3') }
    assert_includes page('/settings'),'Before deletion'
    assert_equal 404,http('GET','/athletes/1').status
    assert_equal 404,http('GET','/athletes/1/delete').status
  end

  def test_delete_session_competition_template_and_technique
    add_athlete
    add_session
    save('/sessions/1/delete',{})
    assert_equal 0,@s.value('SELECT COUNT(*) FROM attendance')
    assert_equal 0,@s.value('SELECT COUNT(*) FROM session_techniques')
    save('/competitions/new',{'name'=>'Cup','event_on'=>@today,'athlete'=>[1],'result_1'=>'Gold'})
    save('/competitions/1/delete',{})
    assert_equal 0,@s.value('SELECT COUNT(*) FROM entries')
    save('/templates/1/delete',{})
    assert_equal 3,@s.value('SELECT COUNT(*) FROM session_templates')
    add_session
    assert_includes page('/techniques/2/delete'),'1 session topic links'
    save('/techniques/2/delete',{})
    assert_nil @s.find('techniques',2)
    assert_equal [1],@s.rows('SELECT technique_id FROM session_techniques').map { |r| r['technique_id'] }
  end

  def test_edit_topics_and_assessment_pages_are_gone
    add_athlete
    save('/techniques/1/edit',{'name'=>'Takedowns from clinch','category'=>'Standing'})
    assert_equal 'Takedowns from clinch',@s.find('techniques',1)['name']
    save('/techniques/1/edit',{'name'=>'sweeps','category'=>'Bottom game'},422)
    stale = form('/techniques/1/edit')
    save('/techniques/1/edit',{'name'=>'Takedowns','category'=>'Standing'})
    assert_equal 409,http('POST','/techniques/1/edit',stale.merge('name'=>'X','category'=>'Y','submission'=>'a'*32)).status
    assert_equal 404,http('GET','/athletes/1/assess').status
    assert_equal 404,http('POST','/athletes/1/assess',form('/athletes/1/edit').merge('technique_id'=>1,'level'=>3)).status
    refute_includes page('/'),'Skill assessments'
    refute_includes page('/settings'),'Distinct techniques'
  end

  def test_backdated_promotion_and_undo
    add_athlete('blue',2)
    @s.db.execute('UPDATE ranks SET awarded_on=?',[(Date.today-60).iso8601])
    easy_rules
    week_ago = (Date.today-7).iso8601
    save('/sessions/new',{'title'=>'Old','held_on'=>week_ago,'minutes'=>60,'kind'=>'Gi','athlete'=>[1]})
    save('/athletes/1/promote',{'awarded_on'=>(Date.today-90).iso8601,'note'=>'x'},422)
    save('/athletes/1/promote',{'awarded_on'=>(Date.today+1).iso8601},422)
    save('/athletes/1/promote',{'awarded_on'=>(Date.today-10).iso8601},422) # the session a week ago had not happened yet
    save('/athletes/1/promote',{'awarded_on'=>(Date.today-3).iso8601})
    rank = @s.current_rank(1)
    assert_equal [3,(Date.today-3).iso8601],rank.values_at('stripes','awarded_on')
    assert_equal (Date.today-2).iso8601,@s.progress(1)[:since]
    save('/athletes/1/promote',{'awarded_on'=>(Date.today-3).iso8601,'note'=>'again'},422)
    assert_includes page('/athletes/1'),"/athletes/1/promotions/#{rank['id']}/delete"
    save("/athletes/1/promotions/#{rank['id']}/delete",{})
    assert_equal 2,@s.current_rank(1)['stripes']
    baseline = @s.current_rank(1)['id']
    assert_equal 404,http('GET',"/athletes/1/promotions/#{baseline}/delete").status
  end

  def test_measurement_history_and_tournament_entry_removal
    profile = {'name'=>'Dana','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today}
    save('/athletes/new',profile.merge('weight_kg'=>'70','height_cm'=>'170'))
    edits = {'name'=>'Dana','active'=>1}
    save('/athletes/1/edit',edits.merge('weight_kg'=>'72.5','height_cm'=>'170','measured_on'=>(Date.today-1).iso8601))
    save('/athletes/1/edit',edits.merge('weight_kg'=>'72.5','height_cm'=>'170'))
    history = @s.measurements(1)
    assert_equal [[72.5,(Date.today-1).iso8601],[70.0,@today]].sort,history.map { |m| [m['weight_kg'],m['measured_on']] }.sort
    assert_includes page('/athletes/1'),'Measurement history (2)'
    save("/measurements/#{history.last['id']}/delete",{})
    assert_equal 1,@s.measurements(1).size
    save('/competitions/new',{'name'=>'Cup','event_on'=>@today,'athlete'=>[1],'result_1'=>'Silver'})
    assert_includes page('/athletes/1/tournaments/1/delete'),'stays on the team calendar'
    save('/athletes/1/tournaments/1/delete',{})
    assert_equal 0,@s.value('SELECT COUNT(*) FROM entries')
    assert_equal 1,@s.value('SELECT COUNT(*) FROM competitions')
  end

  def test_backup_retention_keeps_daily_and_weekly_copies
    @s.backups.each { |f| File.unlink(File.join(@s.backup_dir,f)) }
    now = Time.now.utc
    names = (0..400).map do |days_ago|
      stamp = (now - days_ago*86_400).strftime('%Y%m%dT%H%M%S%6NZ')
      "#{stamp}-abcdef-auto.sqlite3".tap { |n| File.write(File.join(@s.backup_dir,n),'') }
    end
    burst = (1..40).map { |i| "#{(now + i).strftime('%Y%m%dT%H%M%S%6NZ')}-abcdef-auto.sqlite3" }
    burst.each { |n| File.write(File.join(@s.backup_dir,n),'') }
    File.write(File.join(@s.backup_dir,"#{(now - 500*86_400).strftime('%Y%m%dT%H%M%S%6NZ')}-abcdef-manual.sqlite3"),'')
    @s.prune_auto_backups
    left = @s.backups
    assert_equal 30,(left & burst).size,'newest 30 kept'
    assert_includes left,names[29],'a copy from four weeks ago survives a busy evening'
    assert left.any? { |n| Club::Store.backup_time(n).to_date.between?(Date.today-104,Date.today-98) },'one copy per week for older backups'
    refute left.any? { |n| n.end_with?('auto.sqlite3') && Club::Store.backup_time(n).to_date < Date.today-26*7-7 }
    assert left.any? { |n| n.end_with?('-manual.sqlite3') },'manual copies are never pruned'
    assert_operator left.size,:<,100
  end

  def test_old_submission_tokens_are_pruned_and_bad_forms_rejected
    @s.db.execute("INSERT INTO submissions(token,location,created_on) VALUES ('old','/','2000-01-01')")
    add_athlete
    assert_nil @s.value("SELECT token FROM submissions WHERE token='old'")
    hidden = form('/athletes/new')
    body = URI.encode_www_form(hidden) + '&name=%FF%FE&active=1&belt=white&stripes=0&awarded_on=' + @today
    req = WEBrick::HTTPRequest.new(@config)
    req.parse(StringIO.new("POST /athletes/new HTTP/1.1\r\nHost: 127.0.0.1:4781\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"))
    req.instance_variable_set(:@peeraddr, ['AF_INET', 50000, '127.0.0.1', '127.0.0.1'])
    res = WEBrick::HTTPResponse.new(@config)
    @web.call(req,res)
    assert_equal 303,res.status,'garbled bytes are saved as replacement characters, not a crash'
    assert page('/athletes/2').valid_encoding?
  end

  # --- phone access over the club network ---

  PHONE = '192.168.1.20'
  LAN_HOST = '192.168.1.5:4781'

  def phone_web(clock = -> { Time.now })
    @access = Club::Access.new(@dir, clock: clock)
    Club::Web.new(@s,4781,access:@access,network:true,urls:["http://#{LAN_HOST}"])
  end

  def phone(method, path, params = {}, cookie: nil, web: @phone, ip: PHONE, host: LAN_HOST)
    http(method,path,params,host:host,ip:ip,cookie:cookie,web:web)
  end

  def csrf_for(web)
    http('GET','/settings',{},web:web).body[/name="csrf" value="([^"]+)"/,1]
  end

  def phone_sign_in(password, web: @phone, username: 'admin')
    phone('POST','/login',{'csrf'=>csrf_for(web),'username'=>username,'password'=>password},web:web)
  end

  def session_cookie(res)
    res['Set-Cookie'][/\Anu_ams_session=[^;]+/]
  end

  def set_coach_password(password = 'mat-time-2026', web: @phone)
    res = http('POST','/settings/access',{'csrf'=>csrf_for(web),'password'=>password,'confirmation'=>password},web:web)
    assert_equal 303,res.status,res.body[/role="alert"[^>]*>(.*?)</m,1]
  end

  def test_phones_are_refused_unless_network_mode_is_on
    assert_equal 403,phone('GET','/',{},web:@web).status
    assert_equal 403,phone('GET','/login',{},web:@web).status
  end

  def test_phone_must_sign_in_and_mac_never_does
    @phone = phone_web
    assert_equal 200,http('GET','/',{},web:@phone).status,'the Mac itself needs no password'
    res = phone('GET','/athletes')
    assert_equal [303,'/login'],[res.status,res['Location']]
    assert_includes phone('GET','/login').body,'name="username"'
    assert_equal 401,phone_sign_in('anything').status,'no password set yet'
    assert_equal 401,phone('POST','/athletes/new',{'csrf'=>csrf_for(@phone),'name'=>'X'}).status
    set_coach_password
    assert_equal 0600,File.stat(File.join(@dir,'access.json')).mode & 0777
    refute_includes File.read(File.join(@dir,'access.json')),'mat-time-2026'
    res = phone_sign_in('mat-time-2026')
    assert_equal [303,'/'],[res.status,res['Location']]
    assert_includes res['Set-Cookie'],'HttpOnly'
    assert_includes res['Set-Cookie'],'SameSite=Strict'
    cookie = session_cookie(res)
    assert_equal 200,phone('GET','/athletes',{},cookie:cookie).status
    assert_includes phone('GET','/settings',{},cookie:cookie).body,'Sign out'
    add_athlete
    form = phone('GET','/sessions/new',{},cookie:cookie).body.scan(/<input type="hidden" name="([^"]+)" value="([^"]+)"/).to_h
    res = phone('POST','/sessions/new',form.merge('title'=>'Mat side','held_on'=>@today,'minutes'=>60,'kind'=>'Gi','athlete'=>[1]),cookie:cookie)
    assert_equal 303,res.status,'attendance can be logged from a phone'
    assert_equal 1,@s.value('SELECT COUNT(*) FROM attendance')
    res = phone('POST','/logout',{'csrf'=>csrf_for(@phone)},cookie:cookie)
    assert_includes res['Set-Cookie'],'Max-Age=0'
    assert_equal 303,phone('GET','/athletes',{},cookie:cookie).status,'signed out'
  end

  def test_phone_restrictions_and_address_checks
    @phone = phone_web
    set_coach_password
    cookie = session_cookie(phone_sign_in('mat-time-2026'))
    http('POST','/settings/backup',{'csrf'=>csrf_for(@phone)},web:@phone)
    name = @s.backups.first
    assert_equal 200,http('GET',"/backups/#{name}",{},web:@phone).status
    assert_equal 403,phone('GET',"/backups/#{name}",{},cookie:cookie).status,'no full-journal download on phones'
    refute_includes phone('GET','/settings',{},cookie:cookie).body,'Download ↓'
    @access.add_user('senior','Senior Dana','dana-pass-1','dana-pass-1')
    user_cookie = session_cookie(phone_sign_in('dana-pass-1',username:'senior'))
    assert_equal 403,phone('POST','/settings/access/remove',{'csrf'=>csrf_for(@phone)},cookie:user_cookie).status,'users cannot manage accounts'
    assert File.file?(File.join(@dir,'access.json'))
    assert_equal 200,phone('GET','/',{},cookie:cookie,host:'coach-mac.local:4781').status
    assert_equal 403,phone('GET','/',{},cookie:cookie,host:'evil.example:4781').status,'DNS rebinding'
    assert_equal 403,phone('GET','/',{},cookie:cookie,host:'192.168.1.5:9999').status
    assert_equal 403,phone('GET','/',{},cookie:cookie,ip:'8.8.8.8').status,'internet addresses are refused'
    assert_equal 200,phone('GET','/',{},cookie:cookie,ip:'10.0.0.7').status
    assert_equal 303,phone('GET','/',{},cookie:'nu_ams_session=forged').status
  end

  def test_password_rules_lockout_change_and_expiry
    now = Time.now
    @phone = phone_web(-> { now })
    csrf = csrf_for(@phone)
    assert_equal 422,http('POST','/settings/access',{'csrf'=>csrf,'password'=>'short','confirmation'=>'short'},web:@phone).status
    assert_equal 422,http('POST','/settings/access',{'csrf'=>csrf,'password'=>'long enough 1','confirmation'=>'long enough 2'},web:@phone).status
    set_coach_password
    5.times { assert_equal 401,phone_sign_in('wrong-password').status }
    res = phone_sign_in('mat-time-2026')
    assert_equal 401,res.status
    assert_includes res.body,'Too many wrong passwords'
    now += Club::Access::LOCKOUT_SECONDS + 1
    assert_equal 303,phone_sign_in('mat-time-2026').status,'the lockout ends after 5 minutes'
    cookie = session_cookie(phone_sign_in('mat-time-2026'))
    assert_equal 200,phone('GET','/',{},cookie:cookie).status
    set_coach_password('a-brand-new-pass')
    assert_equal 303,phone('GET','/',{},cookie:cookie).status,'changing the password signs every phone out'
    assert_equal 401,phone_sign_in('mat-time-2026').status
    cookie = session_cookie(phone_sign_in('a-brand-new-pass'))
    now += Club::Access::SESSION_DAYS*86_400 + 1
    assert_equal 303,phone('GET','/',{},cookie:cookie).status,'sessions expire'
    http('POST','/settings/access/remove',{'csrf'=>csrf_for(@phone)},web:@phone)
    assert_equal 401,phone_sign_in('a-brand-new-pass').status
  end

  # --- schedule: planned sessions and repeating trainings ---

  def future(days)
    (Date.today + days).iso8601
  end

  def series_params(extra = {})
    {'title'=>'Group No-Gi','kind'=>'No-Gi','minutes'=>90,'start_time'=>'19:00','weekday'=>%w[2 4],
     'starts_on'=>@today,'ends_on'=>future(27),'technique'=>[1]}.merge(extra)
  end

  def matching_days(from, to, weekdays)
    (Date.iso8601(from)..Date.iso8601(to)).select { |d| weekdays.include?(d.cwday) }.map(&:iso8601)
  end

  def test_planned_sessions_are_future_and_hold_no_attendance
    add_athlete
    save('/sessions/new',{'title'=>'Comp prep','held_on'=>future(5),'start_time'=>'18:30','minutes'=>60,'kind'=>'Gi','athlete'=>[1]},422)
    save('/sessions/new',{'title'=>'Comp prep','held_on'=>future(5),'start_time'=>'25:00','minutes'=>60,'kind'=>'Gi'},422)
    save('/sessions/new',{'title'=>'Comp prep','held_on'=>future(5),'start_time'=>'18:30','minutes'=>60,'kind'=>'Gi'})
    assert_equal '18:30',@s.find('sessions',1)['start_time']
    assert_equal 0,@s.progress(1)[:visits]
    assert_includes page('/sessions/1'),'Planned'
    assert_includes page('/sessions'),'Coming up'
    assert_includes page('/'),'href="/sessions/1"'
    month = Date.iso8601(future(5)).strftime('%Y-%m')
    assert_includes page("/schedule?month=#{month}"),'18:30–19:30 · Comp prep'
    assert_includes page('/sessions/new?date=2030-01-15'),'value="2030-01-15"'
  end

  def test_repeating_training_creates_and_updates_planned_sessions
    save('/series/new',series_params('weekday'=>[]),422)
    save('/series/new',series_params('ends_on'=>future(-1)),422)
    save('/series/new',series_params('ends_on'=>future(400)),422)
    res = save('/series/new',series_params)
    assert_equal '/schedule?saved=1',res['Location']
    expected = matching_days(@today,future(27),[2,4])
    sessions = @s.rows('SELECT * FROM sessions ORDER BY held_on')
    assert_equal expected,sessions.map { |r| r['held_on'] }
    assert sessions.all? { |r| r['start_time']=='19:00' && r['series_id']==1 }
    assert_equal expected.size,@s.value('SELECT COUNT(*) FROM session_techniques WHERE technique_id=1')
    assert_includes page('/schedule'),'Tue, Thu · 19:00'
    # One upcoming session edited on its own stays in the training, marked as edited separately.
    edited = sessions.find { |r| r['held_on'] > @today }
    save("/sessions/#{edited['id']}/edit",{'title'=>'Guest instructor','held_on'=>edited['held_on'],'start_time'=>'18:00','minutes'=>90,'kind'=>'No-Gi'})
    assert_equal [1,1],@s.find('sessions',edited['id']).values_at('series_id','customized')
    assert_includes page("/sessions/#{edited['id']}"),'Edited separately'
    # Moving the training to Mondays drops the other days, but keeps the separately edited session.
    save('/series/1/edit',series_params('weekday'=>%w[1],'start_time'=>'20:00'))
    plain = @s.rows('SELECT * FROM sessions WHERE series_id=1 AND customized=0 ORDER BY held_on')
    assert_equal matching_days(@today,future(27),[1]),plain.map { |r| r['held_on'] }
    assert plain.all? { |r| r['start_time']=='20:00' }
    assert_equal ['Guest instructor','18:00'],@s.find('sessions',edited['id']).values_at('title','start_time')
  end

  def test_series_edit_keeps_attended_sessions_and_delete_keeps_history
    add_athlete
    today_cwday = Date.today.cwday.to_s
    save('/series/new',series_params('weekday'=>[today_cwday],'ends_on'=>future(20)))
    first = @s.rows('SELECT * FROM sessions WHERE held_on=?',@today).first
    save("/sessions/#{first['id']}/edit",{'title'=>first['title'],'held_on'=>@today,'start_time'=>'19:00','minutes'=>90,'kind'=>'No-Gi','athlete'=>[1]})
    assert_equal 1,@s.find('sessions',first['id'])['series_id'],'recording attendance today keeps the session in its series'
    save('/series/1/edit',series_params('weekday'=>[today_cwday],'ends_on'=>future(20),'title'=>'Renamed'))
    assert_equal first['title'],@s.find('sessions',first['id'])['title'],'attended session untouched'
    assert_equal 1,@s.rows('SELECT * FROM sessions WHERE held_on=?',@today).size,'no duplicate for today'
    assert @s.rows('SELECT * FROM sessions WHERE held_on>?',@today).all? { |r| r['title']=='Renamed' }
    assert_includes page('/series/1/delete'),'Delete repeating training'
    save('/series/1/delete',{})
    assert_equal [first['id']],@s.rows('SELECT id FROM sessions').map { |r| r['id'] }
    assert_nil @s.find('sessions',first['id'])['series_id']
    assert_equal 1,@s.value('SELECT COUNT(*) FROM attendance')
    assert_equal 0,@s.value('SELECT COUNT(*) FROM series')
  end

  def test_schedule_pages_render_and_logo_is_served
    save('/series/new',series_params)
    ['/schedule','/schedule?month=2027-02','/schedule?month=nonsense','/schedule?month=2027-13','/schedule/year',
     '/schedule/year?year=2031','/schedule/year?year=x','/series/new','/series/new?template=1','/series/1/edit'].each { |p| page(p) }
    assert_includes page('/series/new?template=1'),'From template'
    assert_includes page('/templates'),'Repeat weekly'
    assert_includes page('/'),'logo-mark.png'
    @phone = phone_web
    %w[/logo.png /logo-mark.png /favicon.png].each do |path|
      res = phone('GET',path)
      assert_equal [200,'image/png'],[res.status,res['Content-Type']],path
    end
    assert_includes phone('GET','/login').body,'logo.png'
  end

  # --- club templates, leaders and attendance reports ---

  def test_club_templates_and_repeat_weekly_prefill
    templates = @s.templates.to_h { |t| [t['name'], t.values_at('title','club','kind','start_time','minutes','weekdays','optional')] }
    assert_equal({'No-Gi training · evening'=>['NU Grappling','NU Grappling','No-Gi','18:00',120,'2,4',0],
                  'No-Gi training · morning'=>['NU Grappling','NU Grappling','No-Gi','09:00',120,'1,3,5',1],
                  'Open mat'=>['NU Grappling','NU Grappling','Open Mat','18:00',120,'6',0],
                  'No-Gi open session · Sunday'=>['NU Grappling','NU Grappling','No-Gi','18:00',120,'7',1]}, templates)
    assert_includes page('/templates'),'Sun · 18:00–20:00'
    body = page('/templates')
    assert_includes body,'Tue, Thu · 18:00–20:00'
    assert_includes body,'Mon, Wed, Fri · 09:00–11:00'
    assert_includes body,'Sat · 18:00–20:00'
    evening = @s.templates.find { |t| t['name'].include?('evening') }['id']
    form = page("/series/new?template=#{evening}")
    assert_match(/name="weekday" value="2" checked/,form)
    assert_match(/name="weekday" value="4" checked/,form)
    refute_match(/name="weekday" value="1" checked/,form)
    save("/templates/#{evening}/edit",{'name'=>'No-Gi training · evening','title'=>'NU Grappling','kind'=>'No-Gi','minutes'=>120,
         'start_time'=>'18:00','leader'=>'Coach Arman','weekdays_shown'=>1,'weekday'=>%w[2 4 6]})
    assert_equal ['2,4,6','Coach Arman'],@s.find('session_templates',evening).values_at('weekdays','leader')
    assert_includes page('/sessions/new'),'value="NU Grappling"'
  end

  def test_leaders_and_monthly_attendance_percentages
    add_athlete
    save('/athletes/new',{'name'=>'Second','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today})
    month_start = Date.new(Date.today.year,Date.today.month,1)
    days = (month_start..Date.today).to_a.last(3)
    days = [Date.today]*3 if days.size < 3
    save('/sessions/new',{'title'=>'NU Grappling','held_on'=>days[0].iso8601,'minutes'=>120,'kind'=>'No-Gi','leader'=>'Coach Arman','athlete'=>[1,2]})
    save('/sessions/new',{'title'=>'NU Grappling','held_on'=>days[1].iso8601,'minutes'=>120,'kind'=>'No-Gi','leader'=>'coach arman ','athlete'=>[1]})
    save('/sessions/new',{'title'=>'NU Grappling','held_on'=>days[2].iso8601,'minutes'=>60,'kind'=>'Open Mat','leader'=>'Senior Dana','athlete'=>[1]})
    save('/sessions/new',{'title'=>'NU Grappling','held_on'=>days[2].iso8601,'minutes'=>60,'kind'=>'Open Mat','leader'=>'Nobody came'}) # not held: no attendance
    save('/sessions/new',{'title'=>'NU Grappling','held_on'=>(Date.today+3).iso8601,'minutes'=>60,'kind'=>'Gi','leader'=>'Coach Arman'}) # planned
    report = @s.attendance_report(month_start,month_start.next_month-1)
    assert_equal [[3,3,100],[1,3,33]],report.map { |r| r.values_at(:visits,:held,:percent) }
    assert_equal [['Coach Arman',2,240],['Senior Dana',1,60]],@s.leader_counts(month_start,month_start.next_month-1).map { |l| l.values_at(:name,:sessions,:minutes) }
    body = page('/reports')
    assert_includes body,'100%'
    assert_includes body,'33%'
    assert_includes body,'Coach Arman'
    refute_includes body,'Nobody came'
    assert_includes page("/reports/year?year=#{Date.today.year}"),'33%'
    assert_includes page('/sessions/1'),'Led by Coach Arman'
    assert_includes page('/sessions/new'),'<option value="Coach Arman">'
    assert_includes page('/'),'67%','dashboard shows the team average'
    %w[/reports?month=2020-01 /reports?month=bad /reports/year?year=1999].each { |p| page(p) }
  end

  # --- tournament divisions and brackets ---

  def entrant(name, gender, birth, weight, belt='blue')
    save('/athletes/new',{'name'=>name,'active'=>1,'belt'=>belt,'stripes'=>0,'awarded_on'=>@today,'gender'=>gender,
                          'birth_date'=>birth,'weight_kg'=>weight})
    @s.value('SELECT MAX(id) FROM athletes')
  end

  def test_divisions_by_age_gender_belt_weight_and_auto_assignment
    a = entrant('Light man','Male','2000-01-01','69')
    b = entrant('Heavy man','Male','2000-01-01','90')
    c = entrant('Woman','Female','2001-05-05','60')
    d = entrant('Teen','Male',(Date.today<<(12*15)).iso8601,'68')
    e = entrant('White belt','Male','1999-01-01','70','white')
    save('/athletes/new',{'name'=>'Bad gender','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today,'gender'=>'Robot'},422)
    save('/competitions/new',{'name'=>'NU Open','event_on'=>@today,'athlete'=>[a,b,c,d,e],"result_#{a}"=>'Registered',"result_#{b}"=>'Registered',
                              "result_#{c}"=>'Registered',"result_#{d}"=>'Registered',"result_#{e}"=>'Registered'})
    save('/competitions/1/divisions/new',{'format'=>'No-Gi','gender'=>'Male','age_min'=>18,'belt'=>%w[blue purple],'weight_max'=>'76'})
    assert_equal 'No-Gi · Male · 18+ yrs · Blue/Purple · up to 76 kg',@s.find('divisions',1)['name']
    save('/competitions/1/divisions/new',{'gender'=>'Female','name'=>'Women open'})
    save('/competitions/1/divisions/new',{'age_min'=>30,'age_max'=>20},422)
    save('/competitions/1/divisions/new',{'weight_max'=>'abc'},422)
    save('/competitions/1/divisions/assign',{})
    division_of = ->(id) { @s.value('SELECT division_id FROM entries WHERE athlete_id=?',id) }
    assert_equal [1,nil,2,nil,nil],[a,b,c,d,e].map { |id| division_of[id] }
    assert_includes page('/competitions/1'),'without a division'
    # A weigh-in replaces the profile weight; moving an athlete by hand.
    entrants = form('/competitions/1/entrants')
    save('/competitions/1/entrants',entrants.merge("weigh_in_#{b}"=>'75.5',"division_#{b}"=>1,"division_#{a}"=>1,"division_#{c}"=>2))
    assert_equal [1,75.5],@s.one('SELECT division_id,weigh_in_kg FROM entries WHERE athlete_id=?',b).values_at('division_id','weigh_in_kg')
    # Editing the entry list keeps divisions and weigh-ins.
    save('/competitions/1/edit',{'name'=>'NU Open','event_on'=>@today,'athlete'=>[a,b,c,d],"result_#{a}"=>'Registered',"result_#{b}"=>'Registered',
                                 "result_#{c}"=>'Registered',"result_#{d}"=>'Registered'})
    assert_equal [1,75.5],@s.one('SELECT division_id,weigh_in_kg FROM entries WHERE athlete_id=?',b).values_at('division_id','weigh_in_kg')
    assert_nil @s.value('SELECT 1 FROM entries WHERE athlete_id=?',e)
    save('/divisions/1/edit',{'format'=>'No-Gi','gender'=>'Male','age_min'=>18,'belt'=>%w[blue],'weight_max'=>'77'})
    assert_equal 'No-Gi · Male · 18+ yrs · Blue · up to 77 kg',@s.find('divisions',1)['name'],'generated names follow new limits'
  end

  def bracket_for(count, event_on = @today)
    ids = (1..count).map { |i| entrant("Fighter #{i}",'Male','2000-01-01','70') }
    results = ids.to_h { |id| ["result_#{id}",'Registered'] }
    save('/competitions/new',{'name'=>'Club tournament','event_on'=>event_on,'athlete'=>ids}.merge(results))
    save('/competitions/1/divisions/new',{'name'=>'All'})
    save('/competitions/1/divisions/assign',{})
    ids
  end

  def winner(match, pick = 1)
    m = @s.find('matches',match)
    save("/matches/#{match}",{'winner'=>m["athlete#{pick}_id"],'method'=>'Submission'})
  end

  def test_bracket_with_byes_results_and_medals
    ids = bracket_for(5)
    save('/divisions/1/bracket',{})
    matches = @s.matches(1)
    assert_equal [4,2,1],matches.group_by { |m| m['round'] }.values.map(&:size),'8-slot bracket: 4, 2, 1 matches'
    byes = matches.select { |m| m['method']=='Bye' }
    assert_equal 3,byes.size,'5 athletes in 8 slots means 3 byes'
    assert_equal ids.sort,matches.select { |m| m['round']==1 }.flat_map { |m| [m['athlete1_id'],m['athlete2_id']] }.compact.sort
    save('/divisions/1/bracket',{},422) # already drawn
    real = matches.find { |m| m['round']==1 && m['method']!='Bye' }
    save("/matches/#{real['id']}",{'winner'=>ids.find { |i| ![real['athlete1_id'],real['athlete2_id']].include?(i) },'method'=>'Points'},422)
    winner(real['id'])
    semis = @s.matches(1).select { |m| m['round']==2 }
    assert semis.all? { |m| m['athlete1_id'] && m['athlete2_id'] },'byes and winners fill the semi-finals'
    semis.each { |m| winner(m['id'],2) }
    final = @s.matches(1).find { |m| m['round']==3 }
    m = @s.find('matches',real['id'])
    save("/matches/#{real['id']}",{'winner'=>m['athlete2_id'],'method'=>'Points'},422) # the next match already has a result
    assert_equal 422,http('POST',"/matches/#{real['id']}",form("/divisions/1").merge('winner'=>'','submission'=>'b'*32)).status
    winner(final['id'])
    final = @s.find('matches',final['id'])
    results = @s.rows('SELECT athlete_id,result FROM entries').to_h { |r| [r['athlete_id'],r['result']] }
    assert_equal 'Gold',results[final['athlete1_id']]
    assert_equal 'Silver',results[final['athlete2_id']]
    assert_equal 2,results.values.count('Bronze'),'both semi-final losers get bronze'
    assert_equal 1,results.values.count('Competed')
    body = page('/divisions/1')
    assert_includes body,'Final'
    assert_includes body,'Semi-finals'
    assert_includes page('/competitions/1'),'Finished'
    # Clearing the final takes the medals away again; clearing the bracket allows a new draw.
    save("/matches/#{final['id']}",{'winner'=>''})
    assert_equal 0,@s.value("SELECT COUNT(*) FROM entries WHERE result='Gold'")
    assert_includes page('/divisions/1/bracket/delete'),'Clear bracket'
    save('/divisions/1/bracket/delete',{})
    assert_empty @s.matches(1)
    save('/divisions/1/bracket',{})
    refute_empty @s.matches(1)
  end

  def test_bracket_rules_two_athletes_future_events_and_deletions
    ids = bracket_for(2, (Date.today+7).iso8601)
    save('/divisions/1/bracket',{})
    assert_equal 1,@s.matches(1).size,'two athletes go straight to a final'
    match = @s.matches(1).first
    res = http('POST',"/matches/#{match['id']}",form('/divisions/1/edit').merge('winner'=>match['athlete1_id'],'method'=>'Submission'))
    assert_equal 422,res.status,'the event has not happened yet'
    assert_includes res.body,'on or after the competition day'
    assert_includes page('/divisions/1'),'Results can be recorded from the competition day'
    entrants = form('/competitions/1/entrants')
    save('/competitions/1/entrants',entrants.merge("division_#{ids[0]}"=>''),422) # bracket exists
    assert_includes page('/athletes/1/delete'),'bracket matches'
    save('/athletes/1/delete',{})
    assert_empty @s.matches(1),'deleting an athlete clears brackets they were in'
    save('/divisions/1/delete',{})
    assert_nil @s.value('SELECT division_id FROM entries WHERE athlete_id=?',ids[1])
    save('/competitions/1/divisions/new',{'name'=>'Solo'})
    save('/competitions/1/divisions/assign',{})
    solo = @s.value("SELECT id FROM divisions WHERE name='Solo'")
    save("/divisions/#{solo}/bracket",{},422) # one athlete is not enough
    save('/competitions/1/delete',{})
    assert_equal 0,@s.value('SELECT COUNT(*) FROM divisions')
  end

  # --- main and free-to-attend trainings ---

  def test_free_sessions_are_extra_and_not_in_percentages
    add_athlete
    save('/athletes/new',{'name'=>'Second','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today})
    morning = @s.templates.find { |t| t['name'].include?('morning') }['id']
    evening = @s.templates.find { |t| t['name'].include?('evening') }['id']
    assert_match(/name="optional" value="1" checked/,page("/templates/#{morning}/use"),'free templates tick the box')
    refute_match(/name="optional" value="1" checked/,page("/templates/#{evening}/use"))
    base = {'title'=>'NU Grappling','held_on'=>@today,'minutes'=>120,'kind'=>'No-Gi','optional_shown'=>1}
    save('/sessions/new',base.merge('athlete'=>[1,2]))                    # main
    save('/sessions/new',base.merge('athlete'=>[1]))                      # main
    save('/sessions/new',base.merge('athlete'=>[2],'optional'=>1))        # free
    save('/sessions/new',base.merge('athlete'=>[2],'optional'=>1))        # free
    assert_equal [0,0,1,1],@s.rows('SELECT optional FROM sessions ORDER BY id').map { |r| r['optional'] }
    month = Date.new(Date.today.year,Date.today.month,1)
    report = @s.attendance_report(month,month.next_month-1).to_h { |r| [r[:athlete]['id'],r.values_at(:visits,:held,:percent,:extra)] }
    assert_equal [2,2,100,0],report[1]
    assert_equal [1,2,50,2],report[2],'free sessions show as extra and do not raise or lower the percentage'
    body = page('/reports')
    assert_includes body,'+2'
    assert_includes body,'plus 2 extra sessions'
    assert_includes page('/sessions/3'),'Free to attend'
    p2 = @s.progress(2)
    assert_equal [1,2,2.0],[p2[:visits],p2[:metrics]['free_sessions'],p2[:bonus]],'free sessions are a bonus, not main attendance'
    # Unticking the box on edit makes a session main again.
    save('/sessions/3/edit',base.merge('athlete'=>[2]))
    assert_equal 0,@s.find('sessions',3)['optional']
    # Repeating trainings pass the flag to every session they create.
    save('/series/new',{'title'=>'NU Grappling','kind'=>'No-Gi','minutes'=>120,'start_time'=>'18:00','weekday'=>%w[7],
                        'starts_on'=>@today,'ends_on'=>(Date.today+20).iso8601,'optional_shown'=>1,'optional'=>1})
    assert @s.rows('SELECT optional FROM sessions WHERE series_id=1').all? { |r| r['optional']==1 }
    assert_includes page('/schedule'),'cal-chip planned free'
  end

  # --- flexible promotion rules ---

  def rule_form(rows, bonus = {})
    data = BONUS.merge(bonus)
    rows.each do |target, path, row, metric, value|
      data["rule_#{target}_#{path}_#{row}_metric"] = metric
      data["rule_#{target}_#{path}_#{row}_value"] = value
    end
    data
  end

  def test_default_rules_need_66_percent_and_minimum_main_sessions
    rules = @s.promotion_rules
    assert_equal [[['main_pct',66.0],['main_sessions',12.0]]],rules['stripe'].map { |p| p.map { |c| [c['metric'],c['value']] } }
    assert_equal [[['main_pct',66.0],['main_sessions',30.0]]],rules['belt'].map { |p| p.map { |c| [c['metric'],c['value']] } }
    body = page('/settings')
    assert_includes body,'Main-session attendance ≥ 66% AND Main sessions attended ≥ 12'
    assert_includes page('/settings/rules'),'Path 3'
  end

  def test_either_or_paths_with_bonus_from_free_sessions_and_competitions
    add_athlete('blue',1)
    save('/athletes/new',{'name'=>'Other','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today})
    # Path 1: at least 66% and 3 main sessions. Path 2: at least 40% AND 8 bonus points.
    save('/settings/rules',rule_form([['stripe',1,1,'main_pct',66],['stripe',1,2,'main_sessions',3],
                                      ['stripe',2,1,'main_pct',40],['stripe',2,2,'bonus',8],
                                      ['belt',1,1,'main_sessions',30]]))
    base = {'title'=>'NU Grappling','held_on'=>@today,'minutes'=>120,'kind'=>'No-Gi','optional_shown'=>1}
    save('/sessions/new',base.merge('athlete'=>[1,2]))
    save('/sessions/new',base.merge('athlete'=>[1,2]))
    save('/sessions/new',base.merge('athlete'=>[2]))
    save('/sessions/new',base.merge('athlete'=>[2]))
    p = @s.progress(1)
    assert_equal [50,2,4],[p[:metrics]['main_pct'],p[:metrics]['main_sessions'],p[:metrics]['main_held']]
    refute p[:ready],'50% is below 66% and there is no bonus yet'
    # A free session (+1) and a competition with a gold medal (+3 +5) bring 9 bonus points.
    save('/sessions/new',base.merge('athlete'=>[1],'optional'=>1))
    save('/competitions/new',{'name'=>'Open','event_on'=>@today,'athlete'=>[1,2],'result_1'=>'Gold','result_2'=>'Withdrew'})
    p = @s.progress(1)
    assert_equal [1,1,1,9.0],[p[:metrics]['free_sessions'],p[:metrics]['competitions'],p[:metrics]['medals'],p[:bonus]]
    assert p[:ready]
    assert_equal 2,p[:ready_path],'ready through the second path'
    assert_equal 50,p[:metrics]['main_pct'],'free sessions do not change the main percentage'
    assert_equal 0,@s.progress(2)[:metrics]['competitions'],'a withdrawal is not a competition entered'
    body = page('/athletes/1')
    assert_includes body,'Path 2 · complete ✓'
    assert_includes body,'1 gold (+5)'
    assert_includes body,'9 bonus points'
    assert_includes page('/athletes/1/promote'),'path 2 of the promotion rules is complete'
    assert_includes page('/athletes'),'Ready for review'
    # Promoting starts a new period: the old competition and sessions no longer count.
    save('/athletes/1/promote',{})
    p = @s.progress(1)
    assert_equal [0,0,0.0],[p[:metrics]['main_sessions'],p[:metrics]['competitions'],p[:bonus]]
    refute p[:ready]
  end

  def test_months_at_rank_and_rule_validation
    add_athlete('blue',1)
    @s.db.execute('UPDATE ranks SET awarded_on=?',[(Date.today<<4).iso8601])
    save('/settings/rules',rule_form([['stripe',1,1,'months',3],['belt',1,1,'months',24]]))
    assert_equal 4,@s.progress(1)[:metrics]['months']
    assert @s.progress(1)[:ready],'four months at the rank meets "at least 3 months"'
    save('/settings/rules',rule_form([['belt',1,1,'months',24]]),422)                 # nothing for stripes
    save('/settings/rules',rule_form([['stripe',1,1,'height',3],['belt',1,1,'months',24]]),422)
    save('/settings/rules',rule_form([['stripe',1,1,'main_pct',120],['belt',1,1,'months',24]]),422)
    save('/settings/rules',rule_form([['stripe',1,1,'main_pct',''],['belt',1,1,'months',24]]),422)
    save('/settings/rules',rule_form([['stripe',1,1,'months',3],['belt',1,1,'months',24]],'bonus_gold'=>''),422)
    # Paths left empty in the middle are skipped and the rest renumbered.
    save('/settings/rules',rule_form([['stripe',2,1,'months',3],['stripe',3,1,'bonus',5],['belt',1,1,'months',24]]))
    assert_equal [1,2],@s.rows("SELECT DISTINCT path FROM promotion_conditions WHERE target='stripe' ORDER BY path").map { |r| r['path'] }
    assert_includes page('/settings'),'<b>OR</b> Bonus points ≥ 5'
  end

  # --- editing repeating trainings in place ---

  def test_series_changes_update_sessions_in_place_and_skip_separate_edits
    save('/series/new',series_params('leader'=>'Coach Arman','weekday'=>%w[1 2 3 4 5 6 7],'starts_on'=>future(1),'ends_on'=>future(10)))
    before = @s.rows('SELECT id, held_on FROM sessions WHERE series_id=1 ORDER BY held_on')
    assert_equal 10,before.size
    # The coach can't make one date: someone else leads it. Only that session changes.
    first = before.first['id']
    s1 = @s.find('sessions',first)
    save("/sessions/#{first}/edit",{'title'=>s1['title'],'held_on'=>s1['held_on'],'start_time'=>'19:00','minutes'=>90,'kind'=>'No-Gi','leader'=>'Senior Dana'})
    assert_equal ['Senior Dana',1,1],@s.find('sessions',first).values_at('leader','series_id','customized')
    assert_equal ['Coach Arman'],@s.rows('SELECT DISTINCT leader FROM sessions WHERE id!=?',first).map { |r| r['leader'] }
    # Changing the whole training's leader updates the same sessions (same ids) and skips the edited one.
    save('/series/1/edit',series_params('leader'=>'Coach Bek','weekday'=>%w[1 2 3 4 5 6 7],'starts_on'=>future(1),'ends_on'=>future(10)))
    after = @s.rows('SELECT id, held_on, leader FROM sessions WHERE series_id=1 ORDER BY held_on')
    assert_equal before.map { |r| r['id'] },after.map { |r| r['id'] },'no session was deleted and recreated'
    assert_equal ['Senior Dana'] + ['Coach Bek']*9,after.map { |r| r['leader'] }
    assert_includes page('/schedule'),'(1 edited separately)'
    # Extending the training adds only the new dates; shortening removes only plain empty sessions.
    save('/series/1/edit',series_params('leader'=>'Coach Bek','weekday'=>%w[1 2 3 4 5 6 7],'starts_on'=>future(1),'ends_on'=>future(12)))
    assert_equal before.map { |r| r['id'] },@s.rows('SELECT id FROM sessions WHERE series_id=1 ORDER BY held_on').first(10).map { |r| r['id'] }
    assert_equal 12,@s.value('SELECT COUNT(*) FROM sessions WHERE series_id=1')
    save('/series/1/edit',series_params('leader'=>'Coach Bek','weekday'=>%w[1 2 3 4 5 6 7],'starts_on'=>future(1),'ends_on'=>future(1)))
    assert_equal [first],@s.rows('SELECT id FROM sessions WHERE series_id=1').map { |r| r['id'] }
    assert_equal 0,@s.value("SELECT COUNT(*) FROM sessions s WHERE held_on=? GROUP BY held_on HAVING COUNT(*)>1",future(1)).to_i,'never a duplicate'
  end

  def test_number_of_sessions_sets_the_end_date
    save('/series/new',series_params('weekday'=>%w[2 4],'starts_on'=>@today,'ends_on'=>'','count'=>12))
    dates = @s.rows('SELECT held_on FROM sessions WHERE series_id=1 ORDER BY held_on').map { |r| r['held_on'] }
    assert_equal 12,dates.size
    assert dates.all? { |d| [2,4].include?(Date.iso8601(d).cwday) }
    assert_equal dates.last,@s.find('series',1)['ends_on']
    save('/series/new',series_params('ends_on'=>'','count'=>0),422)
    save('/series/new',series_params('ends_on'=>'','count'=>'abc'),422)
    save('/series/new',series_params('ends_on'=>''),422) # neither an end date nor a number
  end

  def test_upgrade_relinks_sessions_cut_loose_by_earlier_versions
    tue = (Date.today + 1).step(Date.today + 14).find { |d| d.cwday == 2 }
    save('/series/new',series_params('weekday'=>%w[2],'starts_on'=>tue.iso8601,'ends_on'=>(tue+21).iso8601))
    first = @s.rows('SELECT id FROM sessions WHERE series_id=1 ORDER BY held_on').first['id']
    # Simulate a version-8 database where editing that session had detached it.
    @s.db.execute('UPDATE sessions SET series_id=NULL, customized=0, leader=? WHERE id=?',['Guest Coach',first])
    @s.db.execute_batch(File.read(File.join(Club::ROOT,'app','schema_v9.sql')).sub(/ALTER TABLE sessions ADD COLUMN customized[^;]*;/,''))
    assert_equal [1,1,'Guest Coach'],@s.find('sessions',first).values_at('series_id','customized','leader')
    assert_equal 4,@s.value('SELECT COUNT(*) FROM sessions WHERE series_id=1')
  end

  # --- administrator and user accounts ---

  def user_session(username = 'senior', password = 'dana-pass-1')
    @access.add_user(username,'Senior Dana',password,password) unless @access.users.any? { |u| u['username'] == username }
    session_cookie(phone_sign_in(password,username:username))
  end

  def user_form(path, cookie)
    phone('GET',path,{},cookie:cookie).body.scan(/<input type="hidden" name="([^"]+)" value="([^"]+)"/).to_h
  end

  def test_users_do_everyday_work_and_only_the_admin_manages
    @phone = phone_web
    set_coach_password
    add_athlete
    admin = session_cookie(phone_sign_in('mat-time-2026'))
    user = user_session
    assert_includes phone('GET','/',{},cookie:user).body,'Senior Dana'
    # Everyday work is allowed.
    res = phone('POST','/sessions/new',user_form('/sessions/new',user).merge('title'=>'NU Grappling','held_on'=>@today,'minutes'=>120,'kind'=>'No-Gi','leader'=>'Senior Dana','athlete'=>[1]),cookie:user)
    assert_equal 303,res.status
    res = phone('POST','/athletes/1/excusals/new',user_form('/athletes/1/excusals/new',user).merge('reason'=>'Injury','starts_on'=>@today,'ends_on'=>@today),cookie:user)
    assert_equal 303,res.status
    # Administrator-only pages and actions are refused.
    %w[/settings /settings/rules /terms /fund /export/roster.xlsx /athletes/1/promote /sessions/1/delete /athletes/1/delete].each do |path|
      assert_equal 403,phone('GET',path,{},cookie:user).status,path
    end
    assert_equal 403,phone('POST','/sessions/1/delete',{'csrf'=>csrf_for(@phone)},cookie:user).status
    body = phone('GET','/athletes/1',{},cookie:user).body
    refute_includes body,'Delete athlete'
    refute_includes body,'Review promotion'
    refute_includes body,'Student fund'
    refute_includes phone('GET','/',{},cookie:user).body,'href="/settings"'
    # The administrator can do everything from a phone too.
    assert_equal 200,phone('GET','/settings',{},cookie:admin).status
    assert_equal 200,phone('GET','/export/roster.xlsx',{},cookie:admin).status
    assert_includes phone('GET','/settings',{},cookie:admin).body,'Senior Dana'
  end

  def test_account_management_and_own_password
    @phone = phone_web
    set_coach_password
    save('/settings/users/new',{'username'=>'arman','name'=>'Coach Arman','password'=>'arman-pass','confirmation'=>'arman-pass'},303)
    save('/settings/users/new',{'username'=>'ARMAN','name'=>'Copy','password'=>'arman-pass','confirmation'=>'arman-pass'},422)
    save('/settings/users/new',{'username'=>'x','name'=>'Short','password'=>'arman-pass','confirmation'=>'arman-pass'},422)
    save('/settings/users/new',{'username'=>'bek','name'=>'Bek','password'=>'short','confirmation'=>'short'},422)
    arman = @access.users.find { |u| u['username']=='arman' }
    cookie = session_cookie(phone_sign_in('arman-pass',username:'Arman'))
    assert_equal 200,phone('GET','/',{},cookie:cookie).status
    # Own password: wrong current password refused, then changed and signed out.
    res = phone('POST','/account/password',user_form('/account',cookie).merge('current'=>'nope','password'=>'new-pass-99','confirmation'=>'new-pass-99'),cookie:cookie)
    assert_equal 422,res.status
    res = phone('POST','/account/password',user_form('/account',cookie).merge('current'=>'arman-pass','password'=>'new-pass-99','confirmation'=>'new-pass-99'),cookie:cookie)
    assert_equal [303,'/login'],[res.status,res['Location']]
    assert_equal 401,phone_sign_in('arman-pass',username:'arman').status
    cookie = session_cookie(phone_sign_in('new-pass-99',username:'arman'))
    # Disabling an account signs it out and blocks sign-in; deleting removes it.
    save("/settings/users/#{arman['id']}/edit",{'name'=>'Coach Arman','active'=>'0'})
    assert_equal 303,phone('GET','/',{},cookie:cookie).status
    assert_equal 401,phone_sign_in('new-pass-99',username:'arman').status
    assert_includes page("/settings/users/#{arman['id']}/delete"),'Delete account'
    save("/settings/users/#{arman['id']}/delete",{})
    assert_nil @access.user(arman['id'])
  end

  def test_old_single_password_file_becomes_the_administrator
    File.write(File.join(@dir,'access.json'),JSON.generate(Club::Access.new(@dir).send(:secret,'legacy-pass-1')))
    @phone = phone_web
    assert_equal 'admin',@access.admin['username']
    assert_equal 303,phone_sign_in('legacy-pass-1').status
  end

  # --- excused absences and cancelled sessions ---

  def main_session(date, athletes, extra = {})
    save('/sessions/new',{'title'=>'NU Grappling','held_on'=>date,'minutes'=>120,'kind'=>'No-Gi','athlete'=>athletes}.merge(extra))
    @s.value('SELECT MAX(id) FROM sessions')
  end

  def test_excused_absences_do_not_lower_attendance
    add_athlete
    save('/athletes/new',{'name'=>'Other','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>(Date.today-30).iso8601})
    @s.db.execute('UPDATE ranks SET awarded_on=?',[(Date.today-30).iso8601])
    d = ->(n) { (Date.today-n).iso8601 }
    main_session(d[10],[1,2]); main_session(d[8],[2]); main_session(d[6],[2]); main_session(d[4],[1,2])
    month_from, month_to = Date.today-30, Date.today
    row = ->() { @s.attendance_report(month_from,month_to).find { |r| r[:athlete]['id']==1 } }
    assert_equal [2,4,50,0],row.call.values_at(:visits,:held,:percent,:excused)
    save('/athletes/1/excusals/new',{'reason'=>'Injury','starts_on'=>d[9],'ends_on'=>d[5],'note'=>'Shoulder'})
    assert_equal [2,2,100,2],row.call.values_at(:visits,:held,:percent,:excused),'the two sessions while injured no longer count'
    assert_equal 100,@s.progress(1)[:metrics]['main_pct']
    # Attending while excused still counts as attended.
    main_session(d[7],[1,2])
    assert_equal [3,3,100,2],row.call.values_at(:visits,:held,:percent,:excused)
    save('/athletes/1/excusals/new',{'reason'=>'Robot','starts_on'=>d[1],'ends_on'=>d[0]},422)
    save('/athletes/1/excusals/new',{'reason'=>'Exams','starts_on'=>d[0],'ends_on'=>d[3]},422)
    save('/athletes/1/excusals/new',{'reason'=>'Exams','starts_on'=>@today,'ends_on'=>(Date.today+7).iso8601})
    assert_includes page('/athletes'),'Excused · Exams'
    assert_includes page('/athletes/1'),'Excused now · Exams'
    assert_includes page("/reports?month=#{(Date.today-4).strftime('%Y-%m')}"),'<th>Excused</th>'
    save('/excusals/2/edit',{'reason'=>'Travel','starts_on'=>@today,'ends_on'=>@today})
    assert_equal 'Travel',@s.find('excusals',2)['reason']
    save('/excusals/2/delete',{})
    assert_nil @s.find('excusals',2)
  end

  def test_cancelled_sessions_never_count_and_take_no_attendance
    add_athlete
    held = main_session(@today,[1])
    planned = main_session((Date.today+2).iso8601,[])
    save("/sessions/#{held}/cancel",{'reason'=>'Mistake'},422) # has attendance
    save("/sessions/#{planned}/cancel",{'reason'=>'Coach away'})
    assert_equal [1,'Coach away'],@s.find('sessions',planned).values_at('cancelled','cancel_reason')
    assert_includes page("/sessions/#{planned}"),'Restore session'
    month = (Date.today+2).strftime('%Y-%m')
    assert_includes page("/schedule?month=#{month}"),'cancelled'
    save("/sessions/#{planned}/edit",{'title'=>'NU Grappling','held_on'=>@today,'minutes'=>120,'kind'=>'No-Gi','athlete'=>[1]},422)
    save("/sessions/#{planned}/restore",{})
    assert_equal 0,@s.find('sessions',planned)['cancelled']
    # Past session with no attendance that gets cancelled does not count; held ones do.
    month_from = Date.new(Date.today.year,Date.today.month,1)
    assert_equal 1,@s.held_sessions(month_from,month_from.next_month-1).size
  end

  def test_cancel_a_holiday_period_and_repeating_trainings_respect_it
    save('/series/new',series_params('weekday'=>%w[1 2 3 4 5 6 7],'starts_on'=>(Date.today+1).iso8601,'ends_on'=>(Date.today+14).iso8601))
    save('/schedule/cancel',{'starts_on'=>(Date.today+3).iso8601,'ends_on'=>(Date.today+5).iso8601,'reason'=>'Exam week'})
    cancelled = @s.rows('SELECT held_on, cancel_reason FROM sessions WHERE cancelled=1 ORDER BY held_on')
    assert_equal [3,4,5].map { |n| (Date.today+n).iso8601 },cancelled.map { |r| r['held_on'] }
    assert cancelled.all? { |r| r['cancel_reason']=='Exam week' }
    save('/series/1/edit',series_params('leader'=>'Coach Bek','weekday'=>%w[1 2 3 4 5 6 7],'starts_on'=>(Date.today+1).iso8601,'ends_on'=>(Date.today+14).iso8601))
    assert_equal 3,@s.value('SELECT COUNT(*) FROM sessions WHERE cancelled=1'),'editing the training keeps them cancelled'
    save('/schedule/cancel',{'starts_on'=>(Date.today+30).iso8601,'ends_on'=>(Date.today+31).iso8601},422) # nothing there
  end

  # --- terms, student fund, alerts, exports ---

  def add_term(name, from, to)
    save('/terms/new',{'name'=>name,'starts_on'=>from.iso8601,'ends_on'=>to.iso8601})
    @s.value('SELECT MAX(id) FROM terms')
  end

  def test_student_fund_is_one_paid_switch_per_athlete
    add_athlete
    save('/athletes/new',{'name'=>'Other','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today})
    # No term yet: the page shows the current Fall/Spring term and the first click creates it.
    name, = Club::Store.automatic_term
    body = page('/fund')
    assert_includes body,name
    assert_includes body,'0 of 2'
    assert_includes body,'/athletes/1/fund/current/toggle'
    res = save('/athletes/1/fund/current/toggle',{})
    term = @s.term_on['id']
    assert_equal "/fund?term=#{term}&saved=1",res['Location']
    assert_equal name,@s.term_on['name']
    body = page("/fund?term=#{term}")
    assert_includes body,'1 of 2'
    assert_includes body,'✓ Paid'
    refute_match(/amount|Amount|Record payment/,body,'no amounts or forms, just paid or not')
    # Clicking again marks not paid.
    save("/athletes/1/fund/#{term}/toggle",{})
    assert_equal 0,@s.value('SELECT COUNT(*) FROM fund_payments')
    save("/athletes/2/fund/#{term}/toggle",{})
    assert_equal [2],@s.rows('SELECT athlete_id FROM fund_payments').map { |r| r['athlete_id'] }
    # Payments are per term: a new term starts with nobody paid.
    spring = add_term('Next term',Date.iso8601(@s.find('terms',term)['ends_on'])+1,Date.iso8601(@s.find('terms',term)['ends_on'])+120)
    assert_includes page("/fund?term=#{spring}"),'0 of 2'
    refute_includes page('/athletes/1'),'<h2>Student fund</h2>','fund is a switch on the profile, not a section'
    save('/terms/new',{'name'=>'Overlap','starts_on'=>@today,'ends_on'=>(Date.today+400).iso8601},422)
    main_session(@today,[1])
    assert_includes page("/reports?term=#{term}"),name
    assert_includes page("/terms/#{term}/delete"),'student fund payments'
  end

  def test_profile_has_names_nu_id_training_length_attendance_and_fund
    started = (Date.today << 26).iso8601 # 2 years 2 months ago
    data = {'first_name'=>'Aidar','last_name'=>'Sadykov','nu_id'=>'202 412 345','training_since'=>started,
            'birth_date'=>(Date.today << 240).iso8601,'active'=>1,'belt'=>'blue','stripes'=>2,'awarded_on'=>@today}
    save('/athletes/new',data)
    a = @s.find('athletes',1)
    assert_equal ['Aidar Sadykov','Aidar','Sadykov','202412345',started],a.values_at('name','first_name','last_name','nu_id','training_since')
    assert_equal '2 years 2 months',Club::Store.training_length(started,Date.today)
    assert_equal 'Less than a month',Club::Store.training_length(Date.today.iso8601,Date.today)
    assert_equal '1 year',Club::Store.training_length((Date.today << 12).iso8601,Date.today)
    # The same NU ID can't belong to two athletes, and it must be digits.
    save('/athletes/new',data.merge('first_name'=>'Other'),422)
    save('/athletes/new',data.merge('nu_id'=>'abc'),422)
    save('/athletes/new',data.merge('first_name'=>'Other','nu_id'=>''))
    save('/athletes/new',data.merge('first_name'=>'Third','nu_id'=>''))
    term = add_term('This term',Date.today-30,Date.today+30)
    main_session(@today,[1])
    body = page('/athletes/1')
    ['202412345','20 years','2 years 2 months','Blue · 2 stripes','Main attendance · This term','100% · 1 / 1','Overall · This term','Not paid'].each { |t| assert_includes body,t }
    assert_includes page('/athletes'),'202412345'
    # The fund switch on the profile returns to the profile.
    res = save("/athletes/1/fund/#{term}/toggle",{'from'=>'profile'})
    assert_equal '/athletes/1?saved=1',res['Location']
    assert_includes page('/athletes/1'),'✓ Paid'
    assert_includes page('/athletes/1/edit'),'value="Sadykov"'
  end

  def test_sessions_outside_terms_are_extra_on_the_main_track
    add_athlete
    save('/athletes/new',{'name'=>'Other','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today})
    @s.db.execute('UPDATE ranks SET awarded_on=?',[(Date.today-40).iso8601])
    save('/terms/new',{'name'=>'Old term','starts_on'=>(Date.today-40).iso8601,'ends_on'=>(Date.today-15).iso8601})
    main_session((Date.today-20).iso8601,[1,2])
    holiday = main_session((Date.today-5).iso8601,[1])   # after the term ended
    report = @s.attendance_report(Date.today-40,Date.today).to_h { |r| [r[:athlete]['id'],r.values_at(:visits,:held,:percent,:extra,:all_visits,:all_held,:all_percent)] }
    assert_equal [1,1,100,1,2,2,100],report[1]
    assert_equal [1,1,100,0,1,2,50],report[2],'missing a holiday training only lowers the overall track'
    assert_equal [1,1],@s.progress(1)[:metrics].values_at('main_sessions','free_sessions')
    assert_includes page("/sessions/#{holiday}"),'Outside term'
    refute_includes page('/sessions/1'),'Outside term'
  end

  def test_overview_links_to_attendance_for_today_or_last_training
    add_athlete
    refute_includes page('/'),'#attendance'
    main_session((Date.today-3).iso8601,[])
    assert_includes page('/'),'/sessions/1/edit#attendance'
    main_session(@today,[],{'start_time'=>'18:00'})
    body = page('/')
    assert_includes body,'/sessions/2/edit#attendance'
    refute_includes body,'/sessions/1/edit#attendance'
    form = page('/sessions/2/edit')
    assert_includes form,'data-athlete-filter'
    assert_includes form,'data-mark="all"'
  end

  def test_contacts_are_cleaned_and_linked
    data = {"first_name"=>"Aidar","last_name"=>"Sadykov","active"=>1,"belt"=>"white","stripes"=>0,"awarded_on"=>@today,
            "phone"=>"+7 707  123 4567","telegram"=>"https://t.me/aidar_bjj"}
    save("/athletes/new",data)
    assert_equal ["+7 707 123 4567","aidar_bjj"],@s.find("athletes",1).values_at("phone","telegram")
    body = page("/athletes/1")
    assert_includes body,%(href="tel:+77071234567")
    assert_includes body,%(href="https://t.me/aidar_bjj")
    assert_includes body,"@aidar_bjj"
    save("/athletes/new",data.merge("first_name"=>"B","telegram"=>"@ab"),422)
    save("/athletes/new",data.merge("first_name"=>"C","phone"=>"call me"),422)
    save("/athletes/new",data.merge("first_name"=>"D","telegram"=>"@d_user","phone"=>""))
    assert_equal "d_user",@s.find("athletes",2)["telegram"]
  end

  def test_breaks_never_count_as_missed_sessions
    add_athlete
    save('/athletes/new',{'name'=>'Other','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>@today})
    @s.db.execute('UPDATE ranks SET awarded_on=?',[(Date.today-30).iso8601])
    main_session((Date.today-20).iso8601,[1,2])
    main_session((Date.today-10).iso8601,[1])   # in the break: athlete 2 went home
    main_session((Date.today-9).iso8601,[])     # in the break: nobody came
    save('/terms/breaks/new',{'name'=>'Winter break','starts_on'=>(Date.today-12).iso8601,'ends_on'=>(Date.today-5).iso8601})
    save('/terms/breaks/new',{'name'=>'Overlap','starts_on'=>(Date.today-6).iso8601,'ends_on'=>@today},422)
    report = @s.attendance_report(Date.today-30,Date.today).map { |r| [r[:athlete]['id'],[r[:visits],r[:held],r[:percent]]] }.to_h
    assert_equal [1,1,100],report[1],'a break session is extra training, not main'
    full = @s.attendance_report(Date.today-30,Date.today).to_h { |r| [r[:athlete]['id'],r.values_at(:extra,:all_visits,:all_held,:all_percent)] }
    assert_equal [1,2,2,100],full[1],'the overall track counts every session'
    assert_equal [0,1,2,50],full[2]
    assert_equal [1,1,100],report[2],'missing a break session does not count'
    progress = @s.progress(2,@s.current_rank(2))
    assert_equal 1,progress[:visits]
    body = page('/terms')
    assert_includes body,'Winter break'
    assert_includes page('/terms/breaks/1/edit'),'value="Winter break"'
    save('/terms/breaks/1/delete',{})
    assert_equal [1,2,50],@s.attendance_report(Date.today-30,Date.today).find { |r| r[:athlete]['id']==2 }.values_at(:visits,:held,:percent)
  end

  def test_inactivity_alert_lists_athletes_without_recent_training
    add_athlete
    save('/athletes/new',{'name'=>'Regular','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>(Date.today-60).iso8601})
    save('/athletes/new',{'name'=>'Injured','active'=>1,'belt'=>'white','stripes'=>0,'awarded_on'=>(Date.today-60).iso8601})
    @s.db.execute('UPDATE ranks SET awarded_on=?',[(Date.today-60).iso8601])
    main_session((Date.today-20).iso8601,[1,3])
    main_session((Date.today-2).iso8601,[2])
    save('/athletes/3/excusals/new',{'reason'=>'Injury','starts_on'=>(Date.today-10).iso8601,'ends_on'=>(Date.today+10).iso8601})
    names = @s.inactive_athletes.map { |x| x[:athlete]['name'] }
    assert_equal ['Айдар & Тимур'],names,'the regular trained 2 days ago and the injured athlete is excused'
    assert_includes page('/'),'Haven’t trained recently'
    save('/settings/alerts',{'inactive_days'=>30})
    assert_empty @s.inactive_athletes
    save('/settings/alerts',{'inactive_days'=>0},422)
  end

  def test_excel_exports_are_valid_workbooks
    add_athlete
    main_session(@today,[1],'leader'=>'Coach Arman')
    term = add_term('Fall 2026',Date.today-30,Date.today+60)
    save("/athletes/1/fund/#{term}/toggle",{})
    save('/competitions/new',{'name'=>'Open','event_on'=>@today,'athlete'=>[1],'result_1'=>'Gold'})
    { "/export/roster.xlsx" => 'Айдар', "/export/attendance.xlsx?term=#{term}" => 'Coach Arman',
      "/export/sessions.xlsx" => 'NU Grappling', "/export/competitions.xlsx" => 'Gold', "/export/fund.xlsx?term=#{term}" => 'Paid' }.each do |path, text|
      res = http('GET',path)
      assert_equal 200,res.status,path
      assert_equal 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',res['Content-Type']
      assert_match(/attachment; filename=".+\.xlsx"/,res['Content-Disposition'])
      body = res.body.b
      assert body.start_with?("PK\x03\x04".b),path
      assert_includes body,"xl/worksheets/sheet1.xml".b
      assert_includes body.force_encoding('UTF-8').scrub,text,path
    end
    assert_equal 404,http('GET','/export/secrets.xlsx').status
  end

  def test_daily_off_mac_copy
    refute_includes page('/settings'),'Latest:'
    folder = File.join(@dir,'icloud','NU Grappling AMS Backups')
    @s.offsite_dir = folder
    add_athlete
    copies = Dir.children(folder)
    assert_equal ["club-#{@today}.sqlite3"],copies
    page('/athletes')
    assert_equal 1,Dir.children(folder).size,'one copy a day'
    copy = SQLite3::Database.new(File.join(folder,copies.first))
    assert_equal 0,copy.get_first_value('SELECT COUNT(*) FROM athletes'),'copied before the first save of the day'
    copy.close
    assert_includes page('/settings'),'Latest:'
    # Old copies beyond 30 days are pruned on the next day's copy.
    35.times { |i| FileUtils.touch(File.join(folder,"club-#{(Date.today-40+i).iso8601}.sqlite3")) }
    @s.offsite_copy(Date.today+1)
    assert_equal 30,@s.offsite_copies.size
    assert_equal "club-#{(Date.today+1).iso8601}.sqlite3",@s.offsite_copies.first
  end
end
