u = User.find_by_external_id("8265654289651")
s = Purchase.where(seller_id: u.id, purchase_state: "successful").where("price_cents > 0")
puts "PAID #{s.count} #{s.sum(:price_cents)} today=#{s.where('created_at > ?', Time.utc(2026,12,25)).count}"
viol = %w[fhdxou fqunni nurop hqtcxp bpigss]
ids = u.links.where(unique_permalink: viol).pluck(:id)
puts "VIOL_SALES #{s.where(link_id: ids).count}"
s.where('created_at > ?', Time.utc(2026,12,24)).each{|p| puts "#{p.id} #{p.created_at.utc.strftime('%F %T')} #{p.price_cents} #{p.link.name}"}
