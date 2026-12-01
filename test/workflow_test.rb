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
  def http(method,path,params={},host:'127.0.0.1:4781')
    body = URI.encode_www_form(params)
    wire = "#{method} #{path} HTTP/1.1\r\nHost: #{host}\r\n"
    wire += "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.bytesize}\r\n" if method=='POST'
    req = WEBrick::HTTPRequest.new(@config)
    req.parse(StringIO.new(wire+"\r\n"+body))
    res = WEBrick::HTTPResponse.new(@config)
    @web.call(req,res)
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
    assert_equal status,res.status,"#{path}: #{res.body[/role=\"alert\"[^>]*>(.*?)</,1]}"
    res
  end

  def add_athlete(belt='blue',stripes=2)
    res=save('/athletes/new',{'name'=>'Айдар & Тимур','active'=>1,'belt'=>belt,'stripes'=>stripes,'awarded_on'=>@today})
    assert_equal '/athletes/1?saved=1',res['Location']
  end

  def add_session
    save('/sessions/new',{'title'=>'Вечерняя группа','held_on'=>@today,'minutes'=>75,'kind'=>'No-Gi','athlete'=>[1],'technique'=>[1,2]})
  end

  def assessment(level,technique=1)
    save('/athletes/1/assess',{'technique_id'=>technique,'level'=>level,'observed_on'=>@today})
  end

  def easy_rules
    save('/settings/rules',{'stripe_sessions'=>1,'stripe_skills'=>1,'belt_sessions'=>1,'belt_skills'=>1})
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
    assert_includes page('/athletes/1'),'Side control'
    easy_rules
    assert_equal 0,@s.progress(1)[:skills]
    assessment(3)
    assert @s.progress(1)[:ready]
    assessment(2)
    refute @s.progress(1)[:ready]
    assessment(4)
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
    response=save('/techniques/new',{'name'=>'side control','category'=>'Контроль'},422)
    assert_includes response.body,'already in the library'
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
        assert_equal 2,upgraded.value('SELECT COUNT(*) FROM session_templates')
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
    assert_equal 'Мой шаблон',@s.value('SELECT name FROM session_templates WHERE id=1')
    assert_equal 'My category',@s.value("SELECT category FROM techniques WHERE name='Side control'")
    assert_equal ['Side control (club starter 1)','Control'],@s.one('SELECT * FROM techniques WHERE id=1').values_at('name','category')
    assert_equal 1,@s.value('SELECT technique_id FROM template_techniques')
    assert_equal 2,@s.value('SELECT COUNT(*) FROM session_templates')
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
end
