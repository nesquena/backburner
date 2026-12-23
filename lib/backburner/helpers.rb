module Backburner
  module Helpers
    # Loads in instance and class levels
    def self.included(base)
      base.extend self
    end

    # Prints out exception_message based on specified e
    def exception_message(e)
      msg = [ "Exception #{e.class} -> #{e.message}" ]

      base = File.expand_path(Dir.pwd) + '/'
      e.backtrace.each do |t|
        msg << "   #{File.expand_path(t).gsub(base, '')}"
      end if e.backtrace

      msg.join("\n")
    end

    # Given a word with dashes, returns a camel cased version of it.
    #
    # @example
    #   classify('job-name') # => 'JobName'
    #
    def classify(dashed_word)
      dashed_word.to_s.split('-').each { |part| part[0] = part[0].chr.upcase unless part.empty? }.join
    end

    # Given a class, dasherizes the name, used for getting tube names
    #
    # @example
    #   dasherize('JobName') # => "job-name"
    #
    # Two or more hyphens inside a name are kept, so the tube that 'foo__bar' gives, foo--bar, keeps its
    # name when given as a queue name.
    def dasherize(word)
      word = word.to_s.gsub(/(?<=[^-])--+(?=[^-:])/) { |hyphens| '_' * hyphens.size } # classify drops hyphens
      classify(word).gsub(/::/, '/').
            gsub(/([A-Z]+)([A-Z][a-z])/,'\1_\2').
            gsub(/([a-z\d])([A-Z])/,'\1_\2').
            tr("_", "-").downcase
    end

    # Tries to find a constant with the name specified in the argument string:
    #
    # @example
    #   constantize("Module") # => Module
    #   constantize("Test::Unit") # => Test::Unit
    #
    # NameError is raised when the constant is unknown. Given a block, yields each module and the name
    # of the constant it is about to look up in it, so a caller can tell which one failed.
    def constantize(camel_cased_word)
      constant = Object
      constant_names(camel_cased_word).each do |name|
        args = Module.method(:const_get).arity != 1 ? [false] : []
        yield constant, name if block_given?

        if constant.const_defined?(name, *args)
          constant = constant.const_get(name)
        else
          constant = constant.const_missing(name)
        end
      end
      constant
    end

    # The names of the constants constantize looks up in turn
    #
    # @example
    #   constant_names("Test::Unit") # => ["Test", "Unit"]
    #
    def constant_names(camel_cased_word)
      camel_cased_word = camel_cased_word.to_s

      if camel_cased_word.include?('-')
        camel_cased_word = classify(camel_cased_word)
      end

      names = camel_cased_word.split('::')
      names.shift if names.empty? || names.first.empty?
      names
    end

    # Returns configuration options for backburner
    #
    # @example
    #   queue_config.max_job_retries => 3
    #
    def queue_config
      Backburner.configuration
    end

    # Expands a tube to include the prefix
    #
    # @example
    #   expand_tube_name("foo_with_settings:3:100:6") # => <prefix>.foo_with_settings
    #   expand_tube_name("foo") # => <prefix>.foo
    #   expand_tube_name(FooJob) # => <prefix>.foo-job
    #
    def expand_tube_name(tube)
      prefix = queue_config.tube_namespace # nil or false mean no prefix; '' gives names that start with the separator, as in 1.7.0
      separator = queue_config.namespace_separator
      queue_name = if tube.is_a?(String)
        tube
      elsif tube.respond_to?(:queue) # use queue name
        queue = tube.queue
        queue.is_a?(Proc) ? queue.call(tube) : queue
      elsif tube.is_a?(Proc)
        tube.call
      elsif tube.is_a?(Class) # no queue name, use default
        queue_config.primary_queue # tube.name
      else # turn into a string
        tube.to_s
      end
      tube_name = dasherize(queue_name)
      tube_name = [separator.empty? ? prefix : prefix.gsub(/\.$/, ''), tube_name.gsub(namespace_pattern(prefix), '')].join(separator) if prefix
      tube_name = tube_name.gsub(/#{Regexp::escape(separator)}+/, separator) unless separator.empty? # /+/ isn't a regexp
      tube_name.split(':').first
    end

    # What every tube name expand_tube_name gives starts with: the namespace and its separator ('' for a nil or false one)
    #
    # @example
    #   expanded_tube_prefix # => "<prefix>."
    #
    def expanded_tube_prefix
      expand_tube_name('').to_s
    end

    # The namespace as the pattern expand_tube_name strips from the start of a queue name.
    # ceiling: a namespace that is a valid regexp is still matched as one ("app.prod" also strips "app-prod"), because
    # matching it literally would move the jobs of the queue names it matches to other tubes; one that isn't ("app(")
    # used to fail every enqueue and is matched literally.
    def namespace_pattern(prefix)
      Regexp.new("^#{prefix}")
    rescue RegexpError
      Regexp.new("^#{Regexp.escape(prefix)}")
    end

    # Resolves job priority based on the value given. Can be integer, a class or nothing
    #
    # @example
    #  resolve_priority(1000) => 1000
    #  resolve_priority(FooBar) => <queue priority>
    #  resolve_priority(nil) => <default priority>
    #
    def resolve_priority(pri)
      priority = resolve_priority_value(pri)
      return priority if priority
      default = Backburner.configuration.default_priority # can be a label too
      resolve_priority_value(default) || default # left as configured if it isn't a known label
    end

    # Follows a job class's queue_priority and priority labels to a number; nil for nothing,
    # an unknown label or a cycle of labels
    def resolve_priority_value(pri, seen_labels = [])
      if pri.respond_to?(:queue_priority)
        resolve_priority_value(pri.queue_priority, seen_labels)
      elsif pri.is_a?(String) || pri.is_a?(Symbol) # named priority
        label = pri.to_sym
        resolve_priority_value(Backburner.configuration.priority_labels[label], seen_labels + [label]) unless seen_labels.include?(label)
      elsif pri.is_a?(Integer) # numerical
        pri
      end
    end

    # Resolves job respond timeout based on the value given, rounded up to whole seconds. Can be a number,
    # a class or nothing
    #
    # @example
    #  resolve_respond_timeout(1000) => 1000
    #  resolve_respond_timeout(1.5) => 2
    #  resolve_respond_timeout(FooBar) => <queue respond_timeout>
    #  resolve_respond_timeout(nil) => <default respond_timeout>
    #
    def resolve_respond_timeout(ttr)
      if ttr.respond_to?(:queue_respond_timeout)
        resolve_respond_timeout(ttr.queue_respond_timeout)
      elsif ttr.is_a?(Integer) # numerical
        ttr
      elsif ttr.is_a?(Numeric) && ttr.finite? # fractional
        whole_seconds(ttr)
      else # default
        ttr = Backburner.configuration.respond_timeout
        !ttr.is_a?(Integer) && ttr.is_a?(Numeric) && ttr.finite? ? whole_seconds(ttr) : ttr
      end
    end

    # Resolves max retries based on the value given. Can be integer, a class or nothing
    #
    # @example
    #  resolve_max_job_retries(5) => 5
    #  resolve_max_job_retries(FooBar) => <queue max_job_retries>
    #  resolve_max_job_retries(nil) => <default max_job_retries>
    #
    def resolve_max_job_retries(retries)
      if retries.respond_to?(:queue_max_job_retries)
        resolve_max_job_retries(retries.queue_max_job_retries)
      elsif retries.is_a?(Integer) # numerical
        retries
      else # default
        Backburner.configuration.max_job_retries
      end
    end

    # Resolves retry delay based on the value given. Can be a number, a class or nothing
    #
    # @example
    #  resolve_retry_delay(5) => 5
    #  resolve_retry_delay(FooBar) => <queue retry_delay>
    #  resolve_retry_delay(nil) => <default retry_delay>
    #
    def resolve_retry_delay(delay)
      if delay.respond_to?(:queue_retry_delay)
        resolve_retry_delay(delay.queue_retry_delay)
      elsif delay.is_a?(Numeric) && delay.finite? # numerical (the worker rounds the delay it computes from it up)
        delay
      else # default
        Backburner.configuration.retry_delay
      end
    end

    # Resolves retry delay proc based on the value given. Can be proc, a class or nothing
    #
    # @example
    #  resolve_retry_delay_proc(proc) => proc
    #  resolve_retry_delay_proc(FooBar) => <queue retry_delay_proc>
    #  resolve_retry_delay_proc(nil) => <default retry_delay_proc>
    #
    def resolve_retry_delay_proc(proc)
      if proc.respond_to?(:queue_retry_delay_proc)
        resolve_retry_delay_proc(proc.queue_retry_delay_proc)
      elsif proc.is_a?(Proc)
        proc
      else # default
        Backburner.configuration.retry_delay_proc
      end
    end

    # Rounds a delay up to the whole seconds beanstalkd takes, so a job is never ready early
    #
    # @example
    #  whole_seconds(1.5) => 2
    #  whole_seconds(nil) => 0
    #
    def whole_seconds(delay)
      [0, delay.to_f.ceil].max
    end

  end # Helpers
end # Backburner
