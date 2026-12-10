# frozen_string_literal: true

# For EnvHygieneTest: `ruby -r <this> <script>` prints, as the script exits,
# whether the script's daemon polls with FastPolls.
at_exit { puts "fast polls: #{defined?(FastPolls) && Wf::Daemon::Children.ancestors.include?(FastPolls) ? true : false}" }
