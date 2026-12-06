#!/bin/sh
# Optional: do the repo fix with git from a local clone (from the repo root). The GitHub web steps are in the chat.
set -e
git mv sql/components components
git rm -q globals_fix.css
mkdir -p sql/tools
git mv sql/storage_diagnostic.sql sql/tools/storage_diagnostic.sql
git mv sql/sales_bot_schema.sql sql/01_sales_bot_schema.sql
git mv sql/dashboard_policies.sql sql/02_dashboard_policies.sql
git mv sql/stock_migration.sql sql/03_stock_migration.sql
git mv sql/workflow_update_2.sql sql/04_workflow_update_2.sql
git mv sql/reps_admin.sql sql/05_reps_admin.sql
git mv sql/rep_portal.sql sql/06_rep_portal.sql
git mv sql/rep_delete.sql sql/07_rep_delete.sql
git mv sql/catalog.sql sql/08_catalog.sql
git mv sql/security_fix.sql sql/09_security_fix.sql
git mv sql/multitenant_migration.sql sql/10_multitenant_migration.sql
git mv sql/performance_migration.sql sql/11_performance_migration.sql
git mv sql/hotfix_my_app_context.sql sql/12_hotfix_my_app_context.sql
git mv sql/no_limits_migration.sql sql/13_no_limits_migration.sql
git mv sql/subscription_migration.sql sql/14_subscription_migration.sql
git mv sql/chart_migration.sql sql/15_chart_migration.sql
echo "now copy README.md and sql/README.md from the package, then: git add -A && git commit -m 'fix repo layout' && git push"
