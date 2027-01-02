p = Purchase.find_by(id: 327620169)
if p
  puts "buyer=#{p.email.inspect} seller=#{p.seller&.email.inspect} self=#{p.email == p.seller&.email} price=#{p.price_cents} state=#{p.state} created=#{p.created_at} ip=#{p.ip_address}"
end
p2 = Purchase.find_by(id: 364477125)
puts "sale2 buyer=#{p2&.email.inspect} price=#{p2&.price_cents} state=#{p2&.state}"
