-- Commit ids: 40 characters in a git repository with SHA-1 object ids, 64 with SHA-256 ones.
-- gha2db and ghapi2db widen these columns by themselves when they start (they print
-- "Widened commit id column(s) of '<table>' table to varchar(64): <columns>"); run this file by hand
-- on a database where they print "Warning: cannot widen commit id column(s) ...".
-- Only the catalog changes: no table or index is rewritten.
alter table gha_branches alter column sha type varchar(64);
alter table gha_comments alter column commit_id type varchar(64), alter column original_commit_id type varchar(64);
alter table gha_commits alter column sha type varchar(64);
alter table gha_commits_files alter column sha type varchar(64);
alter table gha_commits_roles alter column sha type varchar(64);
alter table gha_events_commits_files alter column sha type varchar(64);
alter table gha_pages alter column sha type varchar(64);
alter table gha_payloads alter column head type varchar(64), alter column befor type varchar(64), alter column commit type varchar(64);
alter table gha_pull_requests alter column base_sha type varchar(64), alter column head_sha type varchar(64), alter column merge_commit_sha type varchar(64);
alter table gha_reviews alter column commit_id type varchar(64);
alter table gha_skip_commits alter column sha type varchar(64);
