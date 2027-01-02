u = User.find_by(email: "uahrar@gmail.com")
p = u.products.alive.order(:created_at).first
puts "#{p.custom_permalink}"
