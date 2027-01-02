u = User.find_by(email: "uahrar@gmail.com")
u.sales.order(:created_at).each_with_index do |s, i|
  puts "sale#{i} id=#{s.id} at=#{s.created_at} state=#{s.state} price=#{s.price_cents} product=#{s.link_id}"
end
puts "purchases_as_buyer=#{Purchase.where(email: u.email).count}"
puts "payments=#{u.payments.count} balances=#{u.balances.count} unpaid=#{u.unpaid_balance_cents} created=#{u.created_at}"
