# frozen_string_literal: true

require "ipaddr"

# Length rules of the DNS wire format, for a host someone typed or a client sent.
#
# A label is written with a one-octet length, so a label over 63 octets cannot be sent at
# all, and a name whose labels add up past 255 octets cannot either. `Resolv` raises for
# both (`Resolv::ResolvError`, and `ArgumentError` from the label writer on older Rubies)
# deep inside name resolution, where the caller only sees an exception that is not on any
# fetch's rescue list. So the check belongs where a URL comes in: an over-long host is a
# bad URL, refused with the same error as a bad scheme, not a network failure.
module DnsHostname
  MAX_LABEL_BYTES = 63
  # The 255-octet wire limit counts one length octet per label plus the root's terminating
  # zero, so the presentation form that fits is at most 253.
  MAX_NAME_BYTES = 253

  # A numeric host never goes through DNS, so the label rules do not apply to it.
  def self.ip_literal?(host)
    IPAddr.new(host)
    true
  rescue IPAddr::Error
    false
  end

  def self.valid?(host)
    host = host.to_s
    return true if host.empty? || ip_literal?(host)

    name = host.delete_suffix(".")
    return false if name.bytesize > MAX_NAME_BYTES

    # An empty label is a name the resolver reads differently than it looks ("a..b"), so it
    # is not a host either.
    name.split(".", -1).all? { |label| !label.empty? && label.bytesize <= MAX_LABEL_BYTES }
  end
end
