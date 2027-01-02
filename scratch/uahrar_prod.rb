u = User.find_by(email: "uahrar@gmail.com")
u.products.alive.order(:created_at).limit(8).each do |p|
  puts "#{p.custom_permalink || p.name.to_s[0,30]} | price=#{p.price_cents} #{p.price_currency_type} native=#{p.native_type}"
end
