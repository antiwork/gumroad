for i in $(seq 1 60); do
  rev=$(curl -sI https://gumroad.com/ | grep -i "^x-revision" | tr -d "\r" | awk '{print $2}')
  echo "$(date -u +%H:%M:%S) $rev"
  case "$rev" in f51928df*) echo "DEPLOYED $rev"; break;; esac
  sleep 20
done
