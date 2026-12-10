cd /tmp/gp9486
echo "== DashboardPage.tsx diff vs main:"; git diff origin/main...HEAD -- app/javascript/components/DashboardPage.tsx | head -60
echo "== branch protection main required:"; gh api repos/antiwork/gumroad/branches/main/protection --jq '{review:.required_pull_request_reviews, checks:.required_status_checks.contexts}' 2>&1 | head -20
