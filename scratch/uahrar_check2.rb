u = User.find_by(email: "uahrar@gmail.com")
puts "username=#{u.username} state=#{u.state} suspended=#{u.suspended?}"
puts "successful_sales=#{u.sales.successful.count} all_sales=#{u.sales.count} gross_cents=#{u.sales.successful.sum(:price_cents)}"
puts "products_alive=#{u.products.alive.count} first_product=#{u.products.order(:created_at).first&.created_at}"
puts "balances=#{u.balances.map { |b| [b.id, b.amount_cents, b.state] }.inspect}"
puts "unpaid=#{u.unpaid_balance_cents}"
s = u.sales.successful.order(:created_at).last
puts "last_sale=#{s&.id} at=#{s&.created_at} price=#{s&.price_cents}"
