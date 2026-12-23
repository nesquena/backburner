require 'dante'

module Backburner
  class CLI

    def self.start(args)
      runner = Dante::Runner.new('backburner')
      runner.description = "Execute a backburner worker process"
      runner.with_options do |opts|
        opts.on("-r", "--require PATH", String, "The path to load as the environment.") do |req|
          options[:require] = req
        end
        opts.on("-q", "--queues QUEUES", String, "The specific queues to work (comma-separated).") do |queues|
          options[:queues] = queues
        end
        opts.on("-e", "--environment ENVIRONMENT", String, "The environment to run Backburner within") do |environment|
          options[:environment] = environment
        end
      end
      # Checked before anything starts, so that with -d the error reaches the caller. With -u or -G
      # the path may be one that only they can read: load_environment checks it after the switch.
      runner.verify_options_hook = lambda do |opts|
        next if opts.fetch(:kill, false) != false || opts[:user] || opts[:group]
        nothing_to_load(opts[:require]) if opts[:require] && !environment_type(opts[:require])
      end
      runner.execute do |opts|
        queues = (opts[:queues] ? opts[:queues].split(',') : nil) rescue nil
        load_environment(opts[:require], opts[:environment])
        Backburner.work(queues)
      end
    end

    protected

      def self.load_environment(file = nil, environment = nil)
        path = file || "."
        case environment_type(path)
        when :rails
          ENV["RAILS_ENV"] = environment if environment && ENV["RAILS_ENV"].nil?
          require "rails"
          require File.expand_path("#{path}/config/environment.rb")
          if defined?(::Rails) && ::Rails.respond_to?(:application)
            # Rails 3
            ::Rails.application.eager_load!
          elsif defined?(::Rails::Initializer)
            # Rails 2.3
            $rails_rake_task = false
            ::Rails::Initializer.run :load_application_classes
          end
        when :padrino
          ENV["RACK_ENV"] = environment if environment && ENV["RACK_ENV"].nil?
          ENV["PADRINO_ROOT"] = path
          require File.expand_path("#{path}/config/boot.rb")
        when :file
          require File.expand_path(path)
        else
          nothing_to_load(file) if file
        end
      end

      # What load_environment finds at path, or nil
      def self.environment_type(path)
        if File.file?(path)
          :file
        elsif File.directory?(path) && File.exist?(File.expand_path("#{path}/config/environment.rb"))
          :rails
        elsif File.directory?(path) && File.exist?(File.expand_path("#{path}/config/boot.rb"))
          :padrino
        end
      end

      def self.nothing_to_load(path)
        abort "Backburner: nothing to load at #{path} (-r takes a Ruby file, or the folder of a Rails or Padrino app)"
      end

  end
end
