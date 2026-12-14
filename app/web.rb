# frozen_string_literal: true
require 'webrick'
require 'uri'
require 'erb'
require_relative 'actions'
require_relative 'access'
require_relative 'exports'
require 'digest'

module Club
  # Fingerprint of the code and pages this process started with. The launcher compares it
  # with the files on disk to notice an older copy of the app that is still running.
  def self.build_id
    files = Dir[File.join(ROOT, '{server.rb,app/*.rb,app/*.sql,views/*.erb}')].sort
    Digest::SHA256.hexdigest(files.map { |f| f + File.binread(f) }.join)[0, 16]
  end
  BUILD = build_id
end

module Club
  NAV = [['/','Overview','grid'],['/athletes','Athletes','people'],['/sessions','Sessions','calendar'],['/schedule','Schedule','clock'],
         ['/templates','Templates','book'],['/techniques','Topics','book'],['/competitions','Competitions','flag'],['/reports','Reports','chart'],['/fund','Student fund','book'],
         ['/settings','Settings','settings']].freeze
  MONTHS = %w[January February March April May June July August September October November December].freeze
  WEEKDAYS = %w[Sun Mon Tue Wed Thu Fri Sat].freeze

  class Page
    # env: {remote:, network:, password_set:, urls:} describing who is viewing and how the server runs.
    def initialize(store, path, csrf, params = {}, env: {})
      @store, @path, @csrf, @params, @env = store, path, csrf, params, env
      @today = Date.today
    end

    def show(message = nil, error: nil)
      @message, @error = message, error
      # Buttons that only post (no page of their own) show their parent page again on an error.
      @path = case @path
      when %r{\A(/competitions/\d+)/divisions/assign\z} then $1
      when %r{\A(/divisions/\d+)/bracket\z} then $1
  when %r{\A(/sessions/\d+)/restore\z} then $1
  when %r{\A/athletes/\d+/fund/} then '/fund'
      when %r{\A/matches/(\d+)\z} then "/divisions/#{(@store.find('matches', $1.to_i) || (raise Missing))['division_id']}"
      else @path
      end
      view = case @path
      when '/' then 'dashboard'
      when '/athletes','/sessions','/techniques','/competitions' then 'list'
      when '/athletes/new',%r{\A/athletes/\d+/edit\z} then 'athlete_form'
      when '/sessions/new',%r{\A/sessions/\d+/edit\z} then 'session_form'
      when '/templates' then 'templates'
      when '/schedule' then 'schedule'
      when '/schedule/year' then 'schedule_year'
      when '/series/new',%r{\A/series/\d+/edit\z} then 'series_form'
      when '/templates/new',%r{\A/templates/\d+/(edit|use)\z} then 'session_form'
      when '/competitions/new',%r{\A/competitions/\d+/edit\z} then 'competition_form'
      when '/techniques/new',%r{\A/techniques/\d+/edit\z} then 'technique_form'
      when %r{/delete\z} then 'delete_confirm'
      when %r{\A/athletes/\d+\z} then 'athlete'
      when %r{\A/sessions/\d+\z} then 'session'
      when %r{\A/competitions/\d+\z} then 'competition'
      when %r{\A/competitions/\d+/divisions/new\z},%r{\A/divisions/\d+/edit\z} then 'division_form'
      when %r{\A/competitions/\d+/entrants\z} then 'entrants_form'
      when %r{\A/divisions/\d+\z} then 'division'
      when '/reports' then 'reports'
      when %r{\A/athletes/\d+/excusals/new\z},%r{\A/excusals/\d+/edit\z} then 'excusal_form'
      when %r{\A/sessions/\d+/cancel\z},'/schedule/cancel' then 'cancel_form'
      when '/terms' then 'terms'
      when '/terms/new',%r{\A/terms/\d+/edit\z} then 'term_form'
      when '/terms/breaks/new',%r{\A/terms/breaks/\d+/edit\z} then 'break_form'
      when '/fund' then 'fund'
      when '/settings/alerts' then 'settings'
      when '/reports/year' then 'reports_year'
      when %r{\A/athletes/\d+/tournaments/(new|\d+/edit)\z} then 'athlete_tournament_form'
      when %r{\A/athletes/\d+/promote\z} then 'promotion_form'
      when '/settings',%r{\A/settings/access} then 'settings'
      when '/settings/rules' then 'promotion_rules'
      when '/account','/account/password' then 'account'
      when '/settings/users/new',%r{\A/settings/users/\d+/edit\z} then 'user_form'
      else raise Missing
      end
      section_path = @path.sub(%r{\A/measurements/}, '/athletes/').sub(%r{\A/series\b}, '/schedule').sub(%r{\A/divisions\b}, '/competitions')
                     .sub(%r{\A/excusals/}, '/athletes/').sub(%r{\A/terms\b}, '/settings')
      @section = NAV.find { |url,_,_| url != '/' && section_path.start_with?(url) } || NAV.first
      @content = render(view)
      render('layout')
    end

    def login_page(error = nil)
      @error = error
      render('login')
    end

    # Page templates are read once when the app starts, so a running server always uses
    # templates that match its own code, even while project files are being updated.
    VIEWS = Dir[File.join(ROOT,'views','*.erb')].to_h do |path|
      [File.basename(path,'.erb'), ERB.new(File.read(path, encoding:'UTF-8'), trim_mode: '-')]
    end.freeze

    def render(name)
      VIEWS.fetch(name).result(binding)
    end

    def h(value)
      ERB::Util.html_escape(value.to_s)
    end

    def date_label(value, year = false)
      d = Date.iso8601(value.to_s)
      "#{d.day} #{MONTHS[d.month-1]}#{year ? " #{d.year}" : ''}"
    end

    def amount(n, forms)
      "#{n} #{n == 1 ? forms.first : forms.last}"
    end

    def pick(table)
      parts = @path.split('/')
      @store.find(table, parts[parts[2] == 'breaks' ? 3 : 2].to_i) || (raise Missing)
    end

    # Describes what a /…/delete path removes, for the confirmation page.
    def delete_info
      parts = @path.split('/')
      id = parts[2].to_i
      case @path
      when %r{\A/athletes/\d+/tournaments/(\d+)/delete\z}
        a = pick('athletes')
        event = @store.athlete_entry($1.to_i, id) || (raise Missing)
        {title: 'Remove tournament result', name: "#{a['name']} · #{event['name']}", back: "/athletes/#{id}",
         detail: 'Only this athlete’s result is removed. The tournament stays on the team calendar.'}
      when %r{\A/athletes/\d+/promotions/(\d+)/delete\z}
        a = pick('athletes')
        rank = @store.current_rank(id)
        raise Missing unless rank['id'] == $1.to_i && rank['baseline'] == 0
        {title: 'Undo promotion', name: "#{a['name']} · #{BELTS[rank['belt']]} belt, #{amount(rank['stripes'],%w[stripe stripes])}",
         back: "/athletes/#{id}", detail: 'The athlete returns to their previous rank and its tracking period.'}
      when %r{\A/measurements/\d+/delete\z}
        record = pick('measurements')
        a = @store.find('athletes', record['athlete_id'])
        {title: 'Delete measurement', name: "#{a['name']} · Measurement from #{date_label(record['measured_on'],true)}", back: "/athletes/#{a['id']}"}
      when %r{\A/divisions/\d+/bracket/delete\z}
        d = pick('divisions')
        {title: 'Clear bracket', name: d['name'], back: "/divisions/#{d['id']}",
         detail: 'All matches and medals in this division are removed so you can draw again. Athletes stay in the division.'}
      when %r{\A/divisions/\d+/delete\z}
        d = pick('divisions')
        {title: 'Delete division', name: d['name'], back: "/competitions/#{d['competition_id']}",
         detail: 'Its bracket is deleted. Its athletes stay entered in the competition without a division.'}
      when %r{\A/excusals/\d+/delete\z}
        e = pick('excusals')
        a = @store.find('athletes', e['athlete_id'])
        {title: 'Delete excused absence', name: "#{a['name']} · #{e['reason']} · #{date_label(e['starts_on'], true)} – #{date_label(e['ends_on'], true)}",
         back: "/athletes/#{a['id']}", detail: 'Sessions in this period count toward their attendance percentage again.'}
      when %r{\A/terms/breaks/\d+/delete\z}
        b = pick('breaks')
        {title: 'Delete break', name: "#{b['name']} · #{date_label(b['starts_on'], true)} – #{date_label(b['ends_on'], true)}",
         back: '/terms', detail: 'Main sessions in these dates count toward attendance again.'}
      when %r{\A/terms/\d+/delete\z}
        t = pick('terms')
        {title: 'Delete term', name: t['name'], back: '/terms', also: @store.dependents('terms', t['id'])}
      when %r{\A/settings/users/(\d+)/delete\z}
        u = @env[:access]&.user($1.to_i)
        raise Missing unless u && u['role'] == 'user'
        {title: 'Delete account', name: "#{u['name']} (#{u['username']})", back: '/settings',
         detail: 'They can no longer sign in. Sessions they led and attendance they recorded stay as they are.'}
      when %r{\A/series/\d+/delete\z}
        r = pick('series')
        {title: 'Delete repeating training', name: "#{r['title']} · #{weekday_names(r['weekdays'])}", back: '/schedule',
         detail: 'Its upcoming sessions without attendance are deleted. Sessions that already happened or have attendance stay in the session log.'}
      when %r{\A/(athletes|sessions|templates|competitions|techniques)/\d+/delete\z}
        table = Actions::DELETABLE.fetch($1)
        record = pick(table)
        noun = {'athletes'=>'athlete','sessions'=>'session','templates'=>'template','competitions'=>'competition','techniques'=>'technique'}[$1]
        back = $1 == 'templates' || $1 == 'techniques' ? "/#{$1}" : "/#{$1}/#{id}"
        detail = 'To keep their history, set the status to Paused instead.' if $1 == 'athletes'
        {title: "Delete #{noun}", name: record['name'] || record['title'], back: back, detail: detail,
         also: @store.dependents(table, id)}
      else raise Missing
      end
    end

WEEKDAY_NAMES = %w[Mon Tue Wed Thu Fri Sat Sun].freeze

# '2,4' -> 'Tue, Thu'
def weekday_names(list)
  list.to_s.split(',').map { |d| WEEKDAY_NAMES[d.to_i - 1] }.join(', ')
end

# Query-string value from the address bar, e.g. ?month=2026-12
    def query(key)
      (@env[:query] || {})[key].to_s
    end

    # "18:00–20:00" from the start time and duration; '' without a start time.
    def time_range(session)
      start = session['start_time'].to_s
      return '' if start.empty?
      h, m = start.split(':').map(&:to_i)
      finish = (h * 60 + m + session['minutes'].to_i) % 1440
      "#{start}–#{format('%02d:%02d', finish / 60, finish % 60)}"
    end

    # "18:00–20:00 · " prefix for sessions that have a start time.
    def time_prefix(session)
      range = time_range(session)
      range.empty? ? '' : "#{range} · "
    end

    # Month (YYYY-MM) from the address bar, or the current month.
    def month_param
      query('month') =~ /\A(\d{4})-(\d{2})\z/ ? Date.new($1.to_i, $2.to_i, 1) : Date.new(@today.year, @today.month, 1)
    rescue ArgumentError
      Date.new(@today.year, @today.month, 1)
    end

    def percent(value)
      value.nil? ? '—' : "#{value}%"
    end

    # The "Free to attend" checkbox, ticked by default when the record (or its template) is free.
    def optional_field(default)
      @optional_default = default
      render('optional_field')
    end

    # Small tag for free-to-attend sessions.
    def free_tag(record)
      record['optional'].to_i == 1 ? ' <span class="tag free">Free</span>' : ''
    end

    # "Main-session attendance ≥ 66% AND Main sessions attended ≥ 12"
    def condition_text(c)
      m = METRICS[c[:metric] || c['metric']] || {label: c['metric'], unit: ''}
      "#{m[:label]} ≥ #{format('%g', c[:goal] || c['value'])}#{m[:unit]}"
    end

    # One line per path, e.g. ["Main-session attendance ≥ 66% AND …", "…"].
    def rule_lines(target)
      @store.promotion_rules[target].map { |path| path.map { |c| condition_text(c) }.join(' AND ') }
    end

    def promotion_checklist(progress)
      @checklist = progress
      render('promotion_checklist')
    end

    # Short roster text for the path closest to complete, e.g. "72% / 66% · 8 / 12 main sessions".
    def progress_summary(progress)
      best = progress[:paths].max_by { |p| p[:checks].count { |c| c[:met] }.to_f / [p[:checks].size, 1].max }
      return 'No rules set' unless best
      best[:checks].map do |c|
        unit = c[:unit] == '%' ? '%' : " #{c[:label].sub(/ attended\z/, '').downcase}"
        "#{c[:actual].nil? ? '—' : format('%g', c[:actual])}#{c[:unit] == '%' ? '%' : ''} / #{format('%g', c[:goal])}#{unit}"
      end.join(' · ')
    end

    def admin?
      @env[:admin] || @env.empty?
    end

    def delete_button(url, label = 'Delete')
      return '' unless admin?
      %(<a class="danger-link" href="#{h(url)}">#{h(label)}</a>)
    end

    # Groups several heading actions (already-escaped HTML) side by side.
    def buttons(*html)
      %(<div class="heading-actions">#{html.compact.join}</div>)
    end

    def val(key, default = '')
      @params.fetch(key,[default]).first
    end

    def selected(key, default)
      @params.empty? ? default.map(&:to_s) : @params.fetch(key,[])
    end

    def fields(version = nil)
      version_tag = version ? %(<input type="hidden" name="version" value="#{h(val('version',version))}">) : ''
      %(<input type="hidden" name="csrf" value="#{h(@csrf)}"><input type="hidden" name="submission" value="#{h(val('submission',SecureRandom.hex(16)))}">#{version_tag})
    end

    def options(pairs, current)
      pairs.map do |v,title|
        %(<option value="#{h(v)}"#{v.to_s == current.to_s ? ' selected' : ''}>#{h(title)}</option>)
      end.join
    end

    def badge(belt, stripes)
      %(<span class="rank"><i class="belt-chip #{h(belt)}"></i>#{h(BELTS.fetch(belt))} · #{h(stripes)}</span>)
    end

    def link(url, label, style = 'primary')
      %(<a class="button #{h(style)}" href="#{h(url)}">#{h(label)}</a>)
    end

    def heading(title, description = nil, action = nil)
      @title = title
      %(<header class="heading"><div><h1>#{h(title)}</h1>#{description ? "<p>#{h(description)}</p>" : ''}</div>#{action}</header>)
    end

    def back(url, label)
      %(<a class="back" href="#{h(url)}"><span aria-hidden="true">←</span> #{h(label)}</a>)
    end

    def blank(title, detail = nil)
      %(<div class="empty"><strong>#{h(title)}</strong>#{detail ? "<p>#{h(detail)}</p>" : ''}</div>)
    end

    def person(row)
      %(<a class="person" href="/athletes/#{row['id']}"><span class="avatar" aria-hidden="true">#{h(row['name'].split.first(2).map { |n| n[0] }.join.upcase)}</span><b>#{h(row['name'])}</b></a>)
    end

    def sessions_table(items)
      @table_sessions = items
      render('sessions_table')
    end
  end

class Web
  # Who is using the app on the Mac that runs it.
  MAC_VIEWER = {'id'=>0, 'username'=>'mac', 'name'=>'This Mac', 'role'=>'admin', 'active'=>true}.freeze
  # Pages and actions only the administrator may use. Users can do the everyday work:
  # sessions, attendance, athletes, excused absences and competitions.
  ADMIN_ONLY = [%r{/delete\z}, %r{\A/settings}, %r{\A/athletes/\d+/promote\z}, %r{\A/backups/},
                %r{\A/terms}, %r{\A/athletes/\d+/fund}, %r{\A/fund}, %r{\A/export}].freeze

  # Files served from public/ without signing in (the sign-in page needs them).
  STATIC = {'/style.css'=>'text/css; charset=utf-8', '/ui.js'=>'text/javascript; charset=utf-8', '/favicon.ico'=>nil,
            '/favicon.png'=>'image/png', '/logo.png'=>'image/png', '/logo-mark.png'=>'image/png'}.freeze

    # access: coach password and sessions; network: true when phones on the LAN may connect;
    # urls: addresses to show the coach for opening the app on a phone.
    def initialize(store, port, access: nil, network: false, urls: [])
      @store, @port, @network, @urls = store, port, network, urls
      @access = access || Access.new(store.dir)
      @csrf = SecureRandom.hex(32)
      @mutex = Mutex.new
    end

    # Makes the day's off-Mac copy on the first request of each day. A failure (iCloud off,
    # disk full) never blocks the app; it is retried the next day and shown in Settings.
    def daily_offsite_copy
      return if @offsite_day == Date.today || !@store.offsite_dir
      @offsite_day = Date.today
      @store.offsite_copy
      @store.offsite_error = nil
    rescue StandardError => e
      @store.offsite_error = e.message
      warn "Off-Mac copy: #{e.class}: #{e.message}"
    end

    def call(req, res)
      res['Cache-Control'] = 'no-store'
      res['Content-Type'] = 'text/html; charset=utf-8'
      res['X-Content-Type-Options'] = 'nosniff'
      res['Referrer-Policy'] = 'no-referrer'
      res['Content-Security-Policy'] = "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
      peer = req.peeraddr.is_a?(Array) ? req.peeraddr[3] : nil
      local = Access.loopback?(peer)
      unless local || (@network && Access.private_network?(peer))
        return fail_with(res,403,'This address may not use the app. Connect from the club network.')
      end
      return fail_with(res,403,'Invalid address.') unless allowed_host?(req['Host'], local)
      path = req.path
      if req.request_method == 'GET' && STATIC.key?(path)
        return res.status = 204 if path == '/favicon.ico'
        res['Content-Type'] = STATIC[path]
        res['Cache-Control'] = 'max-age=3600' if path.end_with?('.png')
        res.body = File.binread(File.join(ROOT,'public',path[1..-1]))
        return
      end
      @mutex.synchronize do
        daily_offsite_copy
        token = req.cookies.find { |c| c.name == Access::COOKIE }&.value
        # The Mac that runs the app is the administrator; everyone else signs in with an account.
        viewer = local ? MAC_VIEWER : @access.user_for(token)
        admin = viewer && viewer['role'] == 'admin'
        env = {remote: !local, network: @network, password_set: @access.password_set?, urls: @urls, query: req.query,
               user: viewer, admin: admin, access: @access}
        if path == '/login' || path == '/logout'
          return login(req, res, local, peer, token)
        end
        unless viewer
          return redirect(res, '/login') if req.request_method == 'GET' && path != '/health'
          return fail_with(res,401,'Sign in again to continue.') unless path == '/health'
        end
        if viewer && !admin && ADMIN_ONLY.any? { |pattern| path.match?(pattern) }
          return fail_with(res,403,'Only the administrator can do this. Ask the head coach.')
        end
        case req.request_method
        when 'GET'
          if path == '/health'
            res['Content-Type'] = 'text/plain'
            res.body = "NU_GRAPPLING_AMS_V1 #{BUILD}"
          elsif path =~ %r{\A/export/([a-z]+)\.xlsx\z}
            filename, bytes = Exports.new(@store, req.query).build($1)
            res['Content-Type'] = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
            res['Content-Disposition'] = %(attachment; filename="#{filename}")
            res.body = bytes
          elsif path.start_with?('/backups/')
            # A backup is the whole journal; it can only be downloaded on the Mac itself.
            return fail_with(res,403,'Download backups on the Mac that runs the app.') unless local
            name = path.delete_prefix('/backups/')
            raise Missing unless @store.backups.include?(name)
            res['Content-Type'] = 'application/vnd.sqlite3'
            res['Content-Disposition'] = %(attachment; filename="#{name}")
            res.body = File.binread(File.join(@store.backup_dir,name))
          else
            msg = {'1'=>'Changes saved.', 'copy'=>'Backup created.', 'access'=>'Account settings saved.',
                   'deleted'=>'Deleted. A backup from just before the deletion is listed in Settings.','partial'=>'Your changes were saved. The automatic backup failed. Check free disk space and create a backup in Settings.'}[req.query['saved']]
            res.body = Page.new(@store,path,@csrf,env:env).show(msg)
          end
        when 'POST'
          params = read_form(req, res) or return
          begin
            if path.start_with?('/settings/access') || path.start_with?('/settings/users')
              dest, notice = access_settings(path, params), 'access'
            elsif path == '/account/password'
              raise InputError, 'On this Mac you are the administrator. Change the administrator password in Settings.' if local
              @access.change_password(viewer['id'], *%w[current password confirmation].map { |k| params.fetch(k,[]).first.to_s })
              res['Set-Cookie'] = "#{Access::COOKIE}=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
              return redirect(res, '/login')
            elsif path == '/settings/backup'
              @store.snapshot('manual')
              dest, notice = '/settings','copy'
            else
              deleting = path.end_with?('/delete')
              # A delete keeps its own copy of the journal from just before the change.
              @store.snapshot('delete') if deleting
              dest = Actions.new(@store,params).save(path)
              notice = deleting ? 'deleted' : '1'
              begin
                @store.snapshot('auto')
              rescue StandardError => e
                warn "Autobackup: #{e.class}: #{e.message}"
                notice = 'partial'
              end
            end
            redirect(res, dest + (dest.include?('?') ? '&' : '?') + 'saved=' + notice)
          rescue InputError, Conflict => e
            res.status = e.is_a?(Conflict) ? 409 : 422
            res.body = Page.new(@store,path,@csrf,params,env:env).show(nil,error:e.message)
          end
        else
          fail_with(res,405,'This method is not supported.')
        end
      end
    rescue Missing
      fail_with(res,404,'Record not found.')
    rescue StandardError => e
      warn e.full_message
      fail_with(res,500,'The operation could not be completed. Check the log in the Terminal window.')
    end

    private

    # The Host header must name this server, which blocks DNS-rebinding pages from other sites.
    # Phones use the Mac's IP address or its Bonjour name (name.local).
    def allowed_host?(host, local)
      return false unless host
      return true if ["127.0.0.1:#{@port}","localhost:#{@port}"].include?(host)
      return false unless @network
      name, port = host =~ /\A\[(.+)\]:(\d+)\z/ ? [$1, $2] : host.split(':', 2)
      return false unless port == @port.to_s
      name.match?(/\A[a-z0-9-]+\.local\z/i) || (IPAddr.new(name) rescue nil) ? true : false
    end

    def login(req, res, local, peer, token)
      return redirect(res, '/') if local
      if req.request_method == 'GET' && req.path == '/login'
        return redirect(res, '/') if @access.signed_in?(token)
        res.body = Page.new(@store,'/login',@csrf).login_page
        return
      end
      return fail_with(res,405,'This method is not supported.') unless req.request_method == 'POST'
      params = read_form(req, res) or return
      if req.path == '/logout'
        @access.sign_out(token)
        res['Set-Cookie'] = "#{Access::COOKIE}=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
        return redirect(res, '/login')
      end
      begin
        new_token = @access.sign_in(params.fetch('username',[]).first, params.fetch('password',[]).first, peer)
        res['Set-Cookie'] = "#{Access::COOKIE}=#{new_token}; Path=/; HttpOnly; SameSite=Strict; Max-Age=#{Access::SESSION_DAYS*86_400}"
        redirect(res, '/')
      rescue InputError => e
        res.status = 401
        res.body = Page.new(@store,'/login',@csrf).login_page(e.message)
      end
    end

    # Account management. Only the administrator gets here (see ADMIN_ONLY).
    def access_settings(path, params)
      value = ->(k) { params.fetch(k, []).first.to_s }
      case path
      when '/settings/access'
        @access.set_admin(value['username'].empty? ? 'admin' : value['username'], value['password'], value['confirmation'])
      when '/settings/access/remove' then @access.remove_all
      when '/settings/access/sign-out' then @access.sign_out_everyone
      when '/settings/users/new' then @access.add_user(value['username'], value['name'], value['password'], value['confirmation'])
      when %r{\A/settings/users/(\d+)/edit\z}
        @access.update_user($1.to_i, name: value['name'], active: value['active'] == '1', password: value['password'], confirmation: value['confirmation'])
      when %r{\A/settings/users/(\d+)/delete\z} then @access.delete_user($1.to_i)
      else raise Missing
      end
      '/settings'
    end

    def read_form(req, res)
      return fail_with(res,413,'This form is too large.') && nil if req.body.to_s.bytesize > 1_000_000
      params = parse_form(req.body.to_s)
      return fail_with(res,400,'The form could not be read. Refresh the page and try again.') && nil unless params
      return fail_with(res,403,'Refresh the page and try again.') && nil unless params.fetch('csrf',[]).first == @csrf
      params
    end

    def redirect(res, location)
      res.status = 303
      res['Location'] = location
      res.body = ''
    end

    # Parses an urlencoded body into {name => [values]}; nil if it is malformed.
    def parse_form(body)
      pairs = URI.decode_www_form(body, Encoding::UTF_8)
      return nil unless pairs.all? { |k, v| k.valid_encoding? && v.valid_encoding? }
      pairs.each_with_object({}) { |(k, v), form| (form[k] ||= []) << v }
    rescue ArgumentError
      nil
    end

    def fail_with(res, code, message)
      res.status = code
      res.body = %(<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><link rel="stylesheet" href="/style.css"><main class="error-page"><h1>#{code}</h1><p>#{ERB::Util.html_escape(message)}</p><a href="/">Back to overview</a></main>)
    end
  end
end
