require File.expand_path('../test_helper', __FILE__)
require 'open3'
require 'tmpdir'
require 'fileutils'
require 'backburner/cli'

describe "Backburner::CLI" do
  before do
    @bin = File.expand_path('../../bin/backburner', __FILE__)
    @lib = File.expand_path('../../lib', __FILE__)
    @dir = Dir.mktmpdir('backburner-cli-test')
    @pid_path = File.join(@dir, 'backburner.pid')
    @log_path = File.join(@dir, 'backburner.log')
  end

  after do
    if File.exist?(@pid_path)
      pid = File.read(@pid_path).to_i
      if pid > 0
        Process.kill('KILL', pid) rescue nil # already gone
        sleep 0.1
      end
    end
    FileUtils.rm_rf(@dir) if @dir && File.exist?(@dir)
  end

  def run_cli(*args, env: {}, load_path: [@lib], chdir: @dir, timeout: 20)
    cmd = [RbConfig.ruby, *load_path.flat_map { |dir| ['-I', dir] }, @bin, *args]
    stdout = stderr = nil
    status = nil
    Open3.popen3(env, *cmd, :chdir => chdir) do |stdin, out, err, wait_thr|
      stdin.close
      out_t = Thread.new { out.read }
      err_t = Thread.new { err.read }
      unless wait_thr.join(timeout)
        Process.kill('KILL', wait_thr.pid) rescue nil # already gone
        wait_thr.join(2)
        flunk "CLI did not exit within #{timeout}s: #{args.inspect}"
      end
      stdout = out_t.value
      stderr = err_t.value
      status = wait_thr.value
    end
    [stdout, stderr, status]
  end

  it "exits non-zero with a message on stderr naming the path when -r does not exist" do
    missing = File.join(@dir, 'no', 'such', 'path.rb')
    _stdout, stderr, status = run_cli('-r', missing)

    refute status.success?, "expected non-zero exit status"
    assert_includes stderr, missing
  end

  it "reports the missing -r path on stderr, exits non-zero, and leaves no daemon or pid file with -d" do
    missing = File.join(@dir, 'missing_app.rb')
    _stdout, stderr, status = run_cli('-d', '-r', missing, '-P', @pid_path, '-l', @log_path)

    refute status.success?, "expected non-zero exit status with -d"
    assert_includes stderr, missing
    refute File.exist?(@pid_path), "expected no pid file to be created"
  end

  it "still stops a running daemon with -k even when -r names a path that does not exist" do
    _out, _err, start_status = run_cli('-d', '-P', @pid_path, '-l', @log_path)
    assert start_status.success?, "expected daemon to start without -r in an empty directory"
    assert File.exist?(@pid_path)
    pid = File.read(@pid_path).to_i
    assert_operator pid, :>, 0

    missing = File.join(@dir, 'no_such_app.rb')
    _out, _err, stop_status = run_cli('-k', '-r', missing, '-P', @pid_path)
    assert stop_status.success?, "expected -k to succeed even with a missing -r path"
    refute File.exist?(@pid_path)
    assert_raises(Errno::ESRCH) { Process.kill(0, pid) }
  end

  it "exits non-zero when -r names a folder that isn't a Rails or Padrino app" do
    _out, err, status = run_cli('-r', @dir)
    refute status.success?, "expected non-zero exit status"
    assert_includes err, @dir
  end

  it "checks the -r path as the -u or -G user, who may be the only one able to read it" do
    app = File.join(@dir, 'app.rb')
    File.write(app, "puts 'loaded'; exit 0\n")
    # Hides app.rb until dante has switched user, which here needs no root
    File.write(File.join(@dir, 'hide_app.rb'), <<-RUBY)
      require 'dante'
      $hidden = #{app.inspect}
      File.singleton_class.prepend(Module.new { def file?(path) path != $hidden && super end })
      Dante::Runner.prepend(Module.new { def switch_user(*) $hidden = nil end })
    RUBY
    hide = { :env => { 'RUBYOPT' => "-rhide_app #{ENV['RUBYOPT']}" }, :load_path => [@lib, @dir] }

    [%w(-u nobody), %w(-G nogroup)].each do |switch|
      out, err, status = run_cli('-r', app, *switch, **hide)
      assert status.success?, "expected the app to load with #{switch}, stderr: #{err}"
      assert_includes out, 'loaded'
    end

    out, err, status = run_cli('-r', app, **hide)
    refute status.success?, "expected non-zero exit status without -u"
    assert_includes err, app
    refute_includes out, 'loaded'

    File.delete(app)
    _out, err, status = run_cli('-r', app, '-u', 'nobody', **hide)
    refute status.success?, "expected non-zero exit status when the -u user finds nothing there"
    assert_includes err, app
  end

  it "loads a plain Ruby file given by relative or absolute path with -r" do
    marker = File.join(@dir, 'loaded.txt')
    env_file = File.join(@dir, 'worker_env.rb')
    File.write(env_file, "File.write(#{marker.inspect}, 'loaded'); exit 0\n")

    _out, err, status = run_cli('-r', './worker_env.rb')
    assert status.success?, "expected relative -r file to load, stderr: #{err}"
    assert_equal 'loaded', File.read(marker)

    File.delete(marker)
    _out, err, status = run_cli('-r', env_file)
    assert status.success?, "expected absolute -r file to load, stderr: #{err}"
    assert_equal 'loaded', File.read(marker)
  end

  it "loads a plain Ruby file given by bare name with -r from its folder" do
    marker = File.join(@dir, 'loaded.txt')
    File.write(File.join(@dir, 'worker_env.rb'), "File.write(#{marker.inspect}, 'loaded'); exit 0\n")

    _out, err, status = run_cli('-r', 'worker_env.rb')
    assert status.success?, "expected bare-name -r file to load, stderr: #{err}"
    assert_equal 'loaded', File.read(marker)
  end

  it "loads a Rails-shaped directory given with -r (including relative path)" do
    app_dir = File.join(@dir, 'rails_app')
    FileUtils.mkdir_p(File.join(app_dir, 'config'))
    stub_lib = File.join(@dir, 'stub_lib')
    FileUtils.mkdir_p(stub_lib)
    File.write(File.join(stub_lib, 'rails.rb'), "module ::Rails; end\n")
    marker = File.join(@dir, 'rails_loaded.txt')
    File.write(File.join(app_dir, 'config', 'environment.rb'),
      "File.write(#{marker.inspect}, ENV['RAILS_ENV'].to_s); exit 0\n")
    # Rails apps have this file too, which alone would make it a Padrino app
    File.write(File.join(app_dir, 'config', 'boot.rb'), "abort 'loaded as a Padrino app'\n")

    _out, err, status = run_cli('-r', './rails_app', '-e', 'staging',
      :env => { 'RAILS_ENV' => nil }, :load_path => [@lib, stub_lib])
    assert status.success?, "expected Rails dir to load, stderr: #{err}"
    assert_equal 'staging', File.read(marker)

    _out, err, status = run_cli('-r', './rails_app', '-e', 'production',
      :env => { 'RAILS_ENV' => 'custom' }, :load_path => [@lib, stub_lib])
    assert status.success?, "expected Rails dir to load with existing RAILS_ENV, stderr: #{err}"
    assert_equal 'custom', File.read(marker)
  end

  it "loads a Padrino-shaped directory given with -r (including relative path)" do
    app_dir = File.join(@dir, 'padrino_app')
    FileUtils.mkdir_p(File.join(app_dir, 'config'))
    marker = File.join(@dir, 'padrino_loaded.txt')
    File.write(File.join(app_dir, 'config', 'boot.rb'),
      "File.write(#{marker.inspect}, [ENV['PADRINO_ROOT'], ENV['RACK_ENV']].join(':')); exit 0\n")

    _out, err, status = run_cli('-r', './padrino_app', '-e', 'production', :env => { 'RACK_ENV' => nil })
    assert status.success?, "expected Padrino dir to load, stderr: #{err}"
    assert_equal './padrino_app:production', File.read(marker)

    _out, err, status = run_cli('-r', './padrino_app', '-e', 'production', :env => { 'RACK_ENV' => 'custom' })
    assert status.success?, "expected Padrino dir to load with existing RACK_ENV, stderr: #{err}"
    assert_equal './padrino_app:custom', File.read(marker)
  end

  it "works only the queues given with -q, and leaves the choice to the worker without it" do
    app = File.join(@dir, 'app.rb')
    File.write(app, "def Backburner.work(*queues) puts queues.inspect end\n")
    [[%w(-q alpha,beta), [["alpha", "beta"]]], [[], [nil]]].each do |args, expected|
      out, err, status = run_cli('-r', app, *args)
      assert status.success?, "expected the worker to start, stderr: #{err}"
      assert_includes out.lines.map(&:chomp), expected.inspect
    end
  end

  it "loads the app in the current folder without -r" do
    FileUtils.mkdir_p(File.join(@dir, 'app', 'config'))
    File.write(File.join(@dir, 'app', 'config', 'boot.rb'), "puts 'loaded'; exit 0\n")

    out, err, status = run_cli(:chdir => File.join(@dir, 'app'))
    assert status.success?, "expected the app to load, stderr: #{err}"
    assert_includes out, 'loaded'
  end
end
