# frozen_string_literal: true
require 'openssl'
require 'json'
require 'ipaddr'
require 'securerandom'
require 'fileutils'

module Club
  # Accounts and sign-in for phones, tablets and other computers on the club network.
  #
  # There is one administrator (the head coach) and any number of users (coaches, senior students).
  # The Mac that runs the app counts as the administrator and never needs to sign in.
  # Accounts live in access.json next to the database, not inside it, so restoring a backup never
  # changes or removes them. Only salted PBKDF2 hashes of passwords are stored.
  class Access
    ITERATIONS = 210_000
    MIN_LENGTH = 8
    SESSION_DAYS = 30
    MAX_FAILURES = 5        # wrong passwords from one address before a lockout
    LOCKOUT_SECONDS = 300
    COOKIE = 'nu_ams_session'
    ROLES = %w[admin user].freeze
    USERNAME = /\A[a-z0-9][a-z0-9._-]{2,29}\z/
    # Only devices on the same home/club network may connect, never the open internet.
    PRIVATE_NETS = %w[10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 fc00::/7 fe80::/10].map { |n| IPAddr.new(n) }.freeze

    def initialize(dir, clock: -> { Time.now })
      @path = File.join(dir, 'access.json')
      @clock = clock
      @sessions = {}   # SHA-256 of token => [user id, expiry time]
      @failures = {}   # address => [count, last failure time]
    end

    def self.loopback?(ip)
      ip && IPAddr.new(ip).loopback?
    rescue IPAddr::InvalidAddressError
      false
    end

    def self.private_network?(ip)
      return false unless ip
      addr = IPAddr.new(ip)
      addr = addr.native if addr.ipv4_mapped?
      PRIVATE_NETS.any? { |net| net.family == addr.family && net.include?(addr) }
    rescue IPAddr::InvalidAddressError
      false
    end

    # --- accounts ---

    # Accounts without their password hashes, administrator first.
    def users
      load['users'].map { |u| u.reject { |k, _| %w[salt iterations hash].include?(k) } }
                   .sort_by { |u| [u['role'] == 'admin' ? 0 : 1, u['username']] }
    end

    def user(id)
      users.find { |u| u['id'] == id }
    end

    def admin
      users.find { |u| u['role'] == 'admin' }
    end

    # Phone mode needs an administrator account, so somebody can always sign in to manage it.
    def password_set?
      !admin.nil?
    end

    # Creates the administrator account, or changes its username and password.
    def set_admin(username, password, confirmation)
      data = load
      existing = data['users'].find { |u| u['role'] == 'admin' }
      username = check_username(data, username, existing && existing['id'])
      check_password(password, confirmation)
      if existing
        existing.merge!('username' => username).merge!(secret(password))
      else
        data['users'] << {'id' => next_id(data), 'username' => username, 'name' => 'Administrator', 'role' => 'admin', 'active' => true}.merge(secret(password))
      end
      save(data)
      sign_out_everyone
    end

    def add_user(username, name, password, confirmation)
      data = load
      raise InputError, 'Create the administrator account first.' unless data['users'].any? { |u| u['role'] == 'admin' }
      username = check_username(data, username, nil)
      name = name.to_s.strip
      raise InputError, 'Enter the person’s name.' if name.empty?
      raise InputError, 'Use at most 100 characters for the name.' if name.length > 100
      check_password(password, confirmation)
      data['users'] << {'id' => next_id(data), 'username' => username, 'name' => name, 'role' => 'user', 'active' => true}.merge(secret(password))
      save(data)
    end

    # Changes a user's name, active flag and (if given) password. The administrator is changed with set_admin.
    def update_user(id, name:, active:, password: '', confirmation: '')
      data = load
      record = data['users'].find { |u| u['id'] == id && u['role'] == 'user' } || (raise Missing)
      name = name.to_s.strip
      raise InputError, 'Enter the person’s name.' if name.empty?
      record['name'] = name[0, 100]
      record['active'] = active
      unless password.to_s.empty?
        check_password(password, confirmation)
        record.merge!(secret(password))
      end
      save(data)
      sign_out_user(id) unless active && password.to_s.empty?
    end

    def delete_user(id)
      data = load
      raise Missing unless data['users'].reject! { |u| u['id'] == id && u['role'] == 'user' }
      save(data)
      sign_out_user(id)
    end

    # Any signed-in person changing their own password.
    def change_password(id, current, password, confirmation)
      data = load
      record = data['users'].find { |u| u['id'] == id } || (raise Missing)
      raise InputError, 'Your current password is not correct.' unless correct?(record, current.to_s)
      check_password(password, confirmation)
      record.merge!(secret(password))
      save(data)
      sign_out_user(id)
    end

    # Deletes every account: phones and other computers can no longer sign in.
    def remove_all
      FileUtils.rm_f(@path)
      sign_out_everyone
    end

    # --- signing in ---

    # Returns a new session token, or raises InputError.
    def sign_in(username, password, ip)
      count, last = @failures[ip]
      if count && count >= MAX_FAILURES && @clock.call - last < LOCKOUT_SECONDS
        raise InputError, 'Too many wrong passwords. Wait 5 minutes and try again.'
      end
      record = load['users'].find { |u| u['username'] == username.to_s.strip.downcase && u['active'] }
      unless record && correct?(record, password.to_s)
        @failures[ip] = [(count && @clock.call - last < LOCKOUT_SECONDS ? count : 0) + 1, @clock.call]
        raise InputError, 'Wrong username or password.'
      end
      @failures.delete(ip)
      token = SecureRandom.urlsafe_base64(32)
      @sessions[key(token)] = [record['id'], @clock.call + SESSION_DAYS * 86_400]
      token
    end

    # The signed-in account for a session cookie, or nil.
    def user_for(token)
      return nil if token.nil? || token.empty?
      now = @clock.call
      @sessions.delete_if { |_, (_, expiry)| expiry < now }
      id, = @sessions[key(token)]
      found = id && user(id)
      found if found && found['active']
    end

    def signed_in?(token)
      !user_for(token).nil?
    end

    def sign_out(token)
      @sessions.delete(key(token.to_s))
    end

    def sign_out_user(id)
      @sessions.delete_if { |_, (user_id, _)| user_id == id }
    end

    def sign_out_everyone
      @sessions.clear
    end

    private

    # Reads access.json. Version-1 files held only the coach password; they become the administrator.
    def load
      return {'users' => []} unless File.file?(@path)
      data = JSON.parse(File.read(@path))
      if data.key?('hash') && !data.key?('users')
        data = {'users' => [{'id' => 1, 'username' => 'admin', 'name' => 'Administrator', 'role' => 'admin', 'active' => true}
                              .merge(data.slice('salt', 'iterations', 'hash'))]}
      end
      data
    end

    def save(data)
      temp = @path + '.partial'
      File.open(temp, File::WRONLY | File::CREAT | File::TRUNC, 0600) { |f| f.write(JSON.generate(data)) }
      File.rename(temp, @path)
    end

    def next_id(data)
      (data['users'].map { |u| u['id'] }.max || 0) + 1
    end

    def check_username(data, username, own_id)
      name = username.to_s.strip.downcase
      raise InputError, 'Usernames are 3–30 characters: letters, digits, dots, dashes or underscores.' unless name.match?(USERNAME)
      raise InputError, 'This username is already taken.' if data['users'].any? { |u| u['username'] == name && u['id'] != own_id }
      name
    end

    def check_password(password, confirmation)
      raise InputError, "Use at least #{MIN_LENGTH} characters for the password." if password.to_s.length < MIN_LENGTH
      raise InputError, 'Use at most 200 characters for the password.' if password.length > 200
      raise InputError, 'The two passwords do not match.' unless password == confirmation
    end

    def secret(password)
      salt = SecureRandom.random_bytes(16)
      {'salt' => [salt].pack('m0'), 'iterations' => ITERATIONS, 'hash' => [digest(password, salt, ITERATIONS)].pack('m0')}
    end

    def key(token)
      OpenSSL::Digest::SHA256.hexdigest(token)
    end

    def digest(password, salt, iterations)
      OpenSSL::PKCS5.pbkdf2_hmac(password, salt, iterations, 32, OpenSSL::Digest::SHA256.new)
    end

    def correct?(record, password)
      expected = record.fetch('hash').unpack1('m0')
      actual = digest(password, record.fetch('salt').unpack1('m0'), record.fetch('iterations'))
      expected.bytesize == actual.bytesize && expected.bytes.zip(actual.bytes).reduce(0) { |acc, (a, b)| acc | (a ^ b) }.zero?
    end
  end
end
