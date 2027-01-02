u = User.find_by(email: "uahrar@gmail.com")
if u.nil?
  puts "USER_NOT_FOUND"
else
  puts "user_id=#{u.id} created=#{u.created_at} confirmed=#{u.confirmed?} username=#{u.username.inspect}"
  puts "sales_successful=#{u.sales.successful.count} sales_all=#{u.sales.count}"
  puts "products=#{u.products.count} published=#{u.products.alive.count}"
  puts "balance=#{u.balance&.id} unpaid_cents=#{u.unpaid_balance_cents}"
  puts "payouts=#{u.payments.count}"
  puts "suspended=#{u.suspended?}"
end
