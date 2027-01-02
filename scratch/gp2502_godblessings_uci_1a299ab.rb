u = User.find_by(email: "kushwahaindrajeet670@gmail.com")
puts "user=#{u&.id} unpaid=#{u&.unpaid_balance_cents}"
UserComplianceInfo.where(user_id: u.id).order(:id).each do |c|
  puts "uci id=#{c.id} created=#{c.created_at} updated=#{c.updated_at} first=#{c.first_name} last=#{c.last_name} bday=#{c.birthday} country=#{c.country} biz=#{c.is_business?}"
end
puts "alive_uci=#{u.alive_user_compliance_info&.id}"
u.alive_bank_accounts.each do |b|
  puts "bank #{b.class} id=#{b.id} holder=#{b.respond_to?(:account_holder_full_name) ? b.account_holder_full_name : 'n/a'} created=#{b.created_at}"
end
u.user_compliance_info_requests.requested.pluck(:field_needed).uniq.each { |f| puts "req #{f}" }
