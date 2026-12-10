# frozen_string_literal: true

module Wf
  # Inbox hooks: agents' open questions forwarded to services the owner
  # configured as [hooks.<name>] tables, each through an adapter executable
  # that speaks adapters/PROTOCOL.md.
  module Hooks
    # name: the table's name; adapter: the command; whitelist: the remote
    # identities whose answers count; settings: every other key, and each
    # sub-table, for the adapter, as read.
    Hook = Struct.new(:name, :adapter, :whitelist, :settings, keyword_init: true)
  end
end
