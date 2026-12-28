require File.expand_path('../test_helper', __FILE__)
require 'open3'
require 'tmpdir'

describe "Backburner tasks" do
  # Runs the tasks in a process of their own, with a Backburner.work that prints what it's given
  def run_tasks(tasks, env = {})
    Dir.mktmpdir('backburner-tasks-test') do |dir|
      File.write(File.join(dir, 'Rakefile'), <<-RUBY)
        require 'backburner'
        require 'backburner/tasks'
        def Backburner.work(queues, options = {})
          worker = options[:worker]
          settings = [:threads_number, :garbage_after].map { |name| worker.send(name) if worker.respond_to?(name) }
          puts [queues, worker, *settings].inspect
          Rake::Task[:environment].reenable # so that it shows for each task that loads it
        end
        task(:environment) { puts 'environment' }
      RUBY
      env = { 'QUEUE' => nil, 'THREADS' => nil, 'GARBAGE' => nil }.merge(env)
      lib = File.expand_path('../../lib', __FILE__)
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-I', lib, '-rrake', '-e', 'Rake.application.run', *tasks, :chdir => dir)
      assert status.success?, err
      out.lines.map(&:chomp)
    end
  end

  it "loads the environment, then works the queues in QUEUE with each task's worker" do
    tasks = %w(work simple:work forking:work threads_on_fork:work threading:work).map { |name| "backburner:#{name}" }
    assert_equal [
      'environment',
      '[["foo", "bar:2"], nil, nil, nil]',
      'environment',
      '[["foo", "bar:2"], Backburner::Workers::Simple, nil, nil]',
      'environment',
      '[["foo", "bar:2"], Backburner::Workers::Forking, nil, nil]',
      'environment',
      '[["foo", "bar:2"], Backburner::Workers::ThreadsOnFork, 3, 7]',
      'environment',
      '[["foo", "bar:2"], Backburner::Workers::Threading, 3, nil]'
    ], run_tasks(tasks, 'QUEUE' => 'foo,bar:2', 'THREADS' => '3', 'GARBAGE' => '7')
  end

  it "leaves the queues and the limits to the worker without QUEUE, THREADS and GARBAGE" do
    assert_equal [
      'environment',
      '[nil, Backburner::Workers::ThreadsOnFork, nil, nil]',
      'environment',
      '[nil, Backburner::Workers::Threading, nil, nil]'
    ], run_tasks(%w(backburner:threads_on_fork:work backburner:threading:work))
  end
end
