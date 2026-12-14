# frozen_string_literal: true
Encoding.default_external = Encoding::UTF_8
File.umask(0077)
$stdout.sync = true # show the address lines immediately, even when logged to a file
begin
  require_relative 'app/web'
rescue LoadError => e
  # Ruby 3+ no longer bundles WEBrick, and the sqlite3 gem must be installed for each Ruby.
  abort "Missing Ruby library (#{e.message}).\nInstall it with:  gem install webrick sqlite3"
end

dir = ENV.fetch('NU_AMS_DATA',File.expand_path('~/Library/Application Support/NU Grappling AMS'))
port = Integer(ENV.fetch('NU_AMS_PORT','4781'))
if ARGV[0] == 'restore'
  abort 'Provide a path to a backup file.' unless ARGV.size == 2
  store = Club::Store.new(dir, recovery: true)
  begin
    name = store.restore(ARGV[1])
    puts 'Journal restored.'
    puts "Previous database saved to #{name}" if name
  ensure
    store.close
  end
  exit
end

network = ARGV.include?('--network')
urls = []
if network
  require 'socket'
  access = Club::Access.new(dir)
  unless access.password_set?
    abort "Phone access needs a coach password.\nStart the app normally, open Settings → Phone access, set a password, then start for phones again."
  end
  host = Socket.gethostname.sub(/\.local\z/i, '')
  ips = Socket.ip_address_list.select(&:ipv4_private?).map(&:ip_address)
  urls = ips.map { |ip| "http://#{ip}:#{port}" }
  urls << "http://#{host}.local:#{port}" if host.match?(/\A[a-z0-9-]+\z/i)
  abort 'This Mac is not connected to a local network (Wi-Fi or Ethernet).' if ips.empty?
end

begin
  # Bind first so a second launch can reopen an already-running workspace.
  server = WEBrick::HTTPServer.new(BindAddress: network ? '0.0.0.0' : '127.0.0.1', Port:port, AccessLog:[],
    Logger:WEBrick::Log.new($stderr,WEBrick::Log::WARN),
    StartCallback: proc {
      puts "NU Grappling AMS · http://127.0.0.1:#{port}"
      if network
        puts 'Shared with phones and tablets on this network. On the phone, open:'
        urls.each { |u| puts "  #{u}" }
      end
      puts 'Keep this window open while using the app. Press Control+C to stop.'
      system('/usr/bin/open',"http://127.0.0.1:#{port}") if ARGV.include?('--open')
    })
rescue Errno::EADDRINUSE
  require 'net/http'
  url = URI("http://127.0.0.1:#{port}/health")
  http = Net::HTTP.new(url.host,url.port,nil)
  http.open_timeout = http.read_timeout = 2
  answer = (http.get(url.path).body rescue nil).to_s
  running = answer.start_with?('NU_GRAPPLING_AMS_V1')
  if running && answer != "NU_GRAPPLING_AMS_V1 #{Club::BUILD}"
    # An older copy is still serving pages that no longer match the files on disk.
    abort "An older version of the app is still running.\nPress Control+C in its Terminal window to stop it, then start the app again."
  elsif running && network
    abort "The app is already running. Stop it (Control+C in its Terminal window), then start it for phones."
  elsif running && ARGV.include?('--open')
    system('/usr/bin/open',"http://127.0.0.1:#{port}")
    exit
  end
  abort "Port #{port} is busy. Set NU_AMS_PORT to choose a different port."
end
begin
  store = Club::Store.new(dir)
  # NU_AMS_OFFSITE: folder for the daily off-Mac copy; "off" turns it off. Default: iCloud Drive.
  offsite = ENV.fetch('NU_AMS_OFFSITE', '')
  store.offsite_dir = offsite == 'off' ? nil : (offsite.empty? ? Club::Store.default_offsite_dir : File.expand_path(offsite))
  app = Club::Web.new(store, port, access: access, network: network, urls: urls)
  server.mount_proc('/') { |req,res| app.call(req,res) }
  %w[INT TERM].each { |sig| trap(sig) { server.shutdown } }
  server.start
ensure
  store.close if store
end
