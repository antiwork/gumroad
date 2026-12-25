u = User.find_by(email: "uahrar@gmail.com")
u.sales.order(:created_at).each do |s|
  puts "id=#{s.id} at=#{s.created_at} state=#{s.state.inspect} price=#{s.price_cents} email=#{s.email.inspect} product=#{s.link&.name.to_s[0,25]} refunded=#{s.refunded? rescue 'n/a'}"
end
puts "successful_paid=#{u.sales.successful.where("price_cents > 0").count}"
puts "product_price_cents_list=#{u.products.alive.limit(5).pluck(:price_cents, :price_currency_type).inspect}"
puts "flags=#{u.flags.inspect[0,200]}"
