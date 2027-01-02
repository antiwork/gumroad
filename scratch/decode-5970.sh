set -e
KEY=$(mktemp); trap 'rm -f $KEY $KEY.pem' EXIT
op document get "Coconut FCM relay sender" --vault Gumclaw > $KEY
EMAIL=$(jq -r .client_email $KEY); jq -r .private_key $KEY > $KEY.pem
b64(){ openssl base64 -A | tr '+/' '-_' | tr -d '='; }
NOW=$(date +%s)
H=$(printf '{"alg":"RS256","typ":"JWT"}' | b64)
C=$(printf '{"iss":"%s","scope":"https://www.googleapis.com/auth/playintegrity","aud":"https://oauth2.googleapis.com/token","iat":%d,"exp":%d}' "$EMAIL" $NOW $((NOW+3600)) | b64)
S=$(printf '%s.%s' "$H" "$C" | openssl dgst -sha256 -sign $KEY.pem | b64)
T=$(curl -s https://oauth2.googleapis.com/token -d grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer -d assertion="$H.$C.$S" | jq -r .access_token)
echo "sa: $EMAIL"
for pkg in com.gumroad.coconut.exact com.example.nonexistent.zz; do
echo "$pkg: $(curl -s -w ' HTTP %{http_code}' -X POST https://playintegrity.googleapis.com/v1/$pkg:decodeIntegrityToken -H "Authorization: Bearer $T" -H 'Content-Type: application/json' -d '{"integrityToken":"invalid-test-token"}' | tr -s ' \n' ' ')"
done
PT=$(gcloud auth print-access-token --scopes=https://www.googleapis.com/auth/androidpublisher 2>/dev/null)
echo "edits: $(curl -s -o /dev/null -w '%{http_code}' -X POST https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.gumroad.coconut.exact/edits -H "Authorization: Bearer $PT")"
