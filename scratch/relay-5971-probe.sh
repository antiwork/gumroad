U=https://coconut-push.$(curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" https://api.cloudflare.com/client/v4/accounts/7c48de80b2886bfac114048cdb29febb/workers/subdomain | jq -r .result.subdomain).workers.dev
K=$(head -c 32 /dev/urandom | base64)
echo "health: $(curl -s $U/health)"
echo "ios challenge: $(curl -s -w ' %{http_code}' -X POST $U/v1/challenge -d "{\"key_id\":\"$K\",\"environment\":\"production\"}" | sed 's/"challenge":"[^"]*"/"challenge":"…"/')"
K2=$(head -c 32 /dev/urandom | base64)
echo "fcm challenge: $(curl -s -w ' %{http_code}' -X POST $U/v1/challenge -d "{\"key_id\":\"$K2\",\"environment\":\"fcm\"}" | sed 's/"challenge":"[^"]*"/"challenge":"…"/')"
P=$(printf '{"challenge":"x","device_id":"00000000-0000-4000-8000-000000000000","token":"%s","encryption_key":"%s","environment":"fcm","app_id":"com.gumroad.coconut.exact"}' $(printf 'a%.0s' {1..40}) $(head -c 32 /dev/urandom | base64) | base64)
echo "fcm register no proof: $(curl -s -w ' %{http_code}' -X POST $U/v1/register -d "{\"key_id\":\"$K2\",\"payload\":\"$P\"}")"
echo "route DELETE no auth: $(curl -s -o /dev/null -w '%{http_code}' -X DELETE $U/v1/routes/$(printf 'a%.0s' {1..64}))"
echo "send no auth: $(curl -s -o /dev/null -w '%{http_code}' -X POST $U/v1/routes/$(printf 'a%.0s' {1..64})/send)"
