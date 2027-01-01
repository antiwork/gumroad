# frozen_string_literal: true

# "localhost" is two addresses. The proxy listens on one of them (::1 on the CI runners), and when it stops, the gem
# tries its port on both until nobody answers. Chrome may hold the same port number on 127.0.0.1, so the gem waited
# 60 seconds and then failed a shard whose examples had all passed.
Billy.configure do |config|
  config.proxy_host = "127.0.0.1"
end

# From https://knapsackpro.com/faq/question/how-to-configure-puffing-billy-gem-with-knapsack-pro-queue-mode
# A patch to `puffing-billy`'s proxy so that it doesn't try to stop
# eventmachine's reactor if it's not running.
module BillyProxyPatch
  def stop
    return unless EM.reactor_running?
    super
  end
end
Billy::Proxy.prepend(BillyProxyPatch)

# A patch to `puffing-billy` to start EM if it has been stopped
Billy.module_eval do
  def self.proxy
    if @billy_proxy.nil? || !(EventMachine.reactor_running? && EventMachine.reactor_thread.alive?)
      proxy = Billy::Proxy.new
      proxy.start
      @billy_proxy = proxy
    else
      @billy_proxy
    end
  end
end

KnapsackPro::Hooks::Queue.before_queue do
  # executes before Queue Mode starts work
  Billy.proxy.start
end

KnapsackPro::Hooks::Queue.after_queue do
  # executes after Queue Mode finishes work
  Billy.proxy.stop
end
