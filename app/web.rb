# frozen_string_literal: true
require 'webrick'
require 'cgi'
require 'erb'
require_relative 'actions'

module Club
  NAV = [['/','Overview','grid'],['/athletes','Athletes','people'],['/sessions','Sessions','calendar'],
         ['/templates','Templates','book'],['/techniques','Techniques','book'],['/competitions','Competitions','flag'],['/settings','Settings','settings']].freeze
  MONTHS = %w[January February March April May June July August September October November December].freeze
  WEEKDAYS = %w[Sun Mon Tue Wed Thu Fri Sat].freeze

  class Page
    def initialize(store, path, csrf, params = {})
      @s, @path, @csrf, @p = store, path, csrf, params
      @today = Date.today
    end

    def show(message = nil, error: nil)
      @message, @error = message, error
      view = case @path
      when '/' then 'dashboard'
      when '/athletes','/sessions','/techniques','/competitions' then 'list'
      when '/athletes/new',%r{\A/athletes/\d+/edit\z} then 'athlete_form'
      when '/sessions/new',%r{\A/sessions/\d+/edit\z} then 'session_form'
      when '/templates' then 'templates'
      when '/templates/new',%r{\A/templates/\d+/(edit|use)\z} then 'session_form'
      when '/competitions/new',%r{\A/competitions/\d+/edit\z} then 'competition_form'
      when '/techniques/new' then 'technique_form'
      when %r{\A/athletes/\d+\z} then 'athlete'
      when %r{\A/sessions/\d+\z} then 'session'
      when %r{\A/competitions/\d+\z} then 'competition'
      when %r{\A/athletes/\d+/assess\z} then 'assess_form'
      when %r{\A/athletes/\d+/tournaments/(new|\d+/edit)\z} then 'athlete_tournament_form'
      when %r{\A/athletes/\d+/promote\z} then 'promotion_form'
      when '/settings','/settings/rules' then 'settings'
      else raise Missing
      end
      @section = NAV.find { |url,_,_| url != '/' && @path.start_with?(url) } || NAV.first
      @content = render(view)
      render('layout')
    end

    def render(name)
      template = File.read(File.join(ROOT,'views',name+'.erb'), encoding:'UTF-8')
      ERB.new(template, trim_mode: '-').result(binding)
    end

    def h(value)
      CGI.escapeHTML(value.to_s)
    end

    def date_label(value, year = false)
      d = Date.iso8601(value.to_s)
      "#{d.day} #{MONTHS[d.month-1]}#{year ? " #{d.year}" : ''}"
    end

    def amount(n, forms)
      "#{n} #{n == 1 ? forms.first : forms.last}"
    end

    def pick(table)
      id = @path.split('/')[2].to_i
      @s.one("SELECT * FROM #{table} WHERE id=?",id) || (raise Missing)
    end

    def val(key, default = '')
      @p.fetch(key,[default]).first
    end

    def selected(key, default)
      @p.empty? ? default.map(&:to_s) : @p.fetch(key,[])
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
    def initialize(store, port)
      @s, @port = store, port
      @csrf = SecureRandom.hex(32)
      @mutex = Mutex.new
    end

    def call(req, res)
      res['Cache-Control'] = 'no-store'
      res['Content-Type'] = 'text/html; charset=utf-8'
      res['X-Content-Type-Options'] = 'nosniff'
      res['Content-Security-Policy'] = "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
      hosts = ["127.0.0.1:#{@port}","localhost:#{@port}"]
      return fail_with(res,403,'Invalid address.') unless hosts.include?(req['Host'])
      path = req.path
      if req.request_method == 'GET' && ['/style.css','/ui.js','/favicon.ico'].include?(path)
        return res.status = 204 if path == '/favicon.ico'
        res['Content-Type'] = path.end_with?('.css') ? 'text/css; charset=utf-8' : 'text/javascript; charset=utf-8'
        res.body = File.binread(File.join(ROOT,'public',path[1..-1]))
        return
      end
      @mutex.synchronize do
        case req.request_method
        when 'GET'
          if path == '/health'
            res['Content-Type'] = 'text/plain'
            res.body = 'NU_GRAPPLING_AMS_V1'
          elsif path.start_with?('/backups/')
            name = path.delete_prefix('/backups/')
            raise Missing unless @s.backups.include?(name)
            res['Content-Type'] = 'application/vnd.sqlite3'
            res['Content-Disposition'] = %(attachment; filename="#{name}")
            res.body = File.binread(File.join(@s.backup_dir,name))
          else
            msg = {'1'=>'Changes saved.', 'copy'=>'Backup created.', 'partial'=>'Your changes were saved. The automatic backup failed. Check free disk space and create a backup in Settings.'}[req.query['saved']]
            res.body = Page.new(@s,path,@csrf).show(msg)
          end
        when 'POST'
          return fail_with(res,413,'This form is too large.') if req.body.to_s.bytesize > 1_000_000
          params = CGI.parse(req.body.to_s)
          return fail_with(res,403,'Refresh the page and try again.') unless params.fetch('csrf',[]).first == @csrf
          begin
            if path == '/settings/backup'
              @s.snapshot('manual')
              dest, notice = '/settings','copy'
            else
              dest = Actions.new(@s,params).save(path)
              notice = '1'
              begin
                @s.snapshot('auto')
              rescue StandardError => e
                warn "Autobackup: #{e.class}: #{e.message}"
                notice = 'partial'
              end
            end
            res.status = 303
            res['Location'] = dest+'?saved='+notice
            res.body = ''
          rescue InputError, Conflict => e
            res.status = e.is_a?(Conflict) ? 409 : 422
            res.body = Page.new(@s,path,@csrf,params).show(nil,error:e.message)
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

    def fail_with(res, code, message)
      res.status = code
      res.body = %(<meta charset="utf-8"><link rel="stylesheet" href="/style.css"><main class="error-page"><h1>#{code}</h1><p>#{CGI.escapeHTML(message)}</p><a href="/">Back to overview</a></main>)
    end
  end
end
