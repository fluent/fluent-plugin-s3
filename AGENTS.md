# Guidance for coding agents

This file is for AI coding agents (Claude Code, Cursor, Codex, Copilot, ...) working in this repository. Humans should read README.md.

## Repository layout

- `lib/fluent/plugin/out_s3.rb` - the `s3` output. It also has the `Compressor` base class and the `gzip`, `json` and `text` compressors.
- `lib/fluent/plugin/in_s3.rb` - the `s3` input, which polls SQS for S3 event notifications and reads the objects. It also has the `Extractor` base class and the `gzip`, `json` and `text` extractors.
- `lib/fluent/plugin/s3_compressor_*.rb` and `s3_extractor_*.rb` - the other formats of `store_as`. Most of them run an external command (`gzip`, `xz`, `lzop` or `columnify`).
- `test/` - tests written with test-unit and rr
- `docs/` - user documentation. The parameters are in `docs/output.md`, `docs/input.md` and `docs/credentials.md`.

Some code exists in more than one place. For example, `out_s3.rb` and `in_s3.rb` each have their own `setup_credentials`, and the compressors have similar code. When you fix one place, check if the others have the same problem.

## Developing

- Install: `bundle install`
- Run all tests: `bundle exec rake test`. This takes about 30 seconds.
- Run one file: `bundle exec ruby -Ilib -Itest test/test_out_s3.rb`. Add `-n test_name` to run only one test.
- Unset `AWS_REGION` before you run the tests. It changes the default of `s3_region`, and some tests expect `us-east-1`.
- Some credential tests in `test/test_out_s3.rb` connect to S3, so they fail in a sandbox without network access. If a test fails, check if it also fails on `master` before you change anything.
- Do not run `test/test_out_s3.rb` twice at the same time. It writes to fixed paths such as `/tmp/s3-test.txt`, so the runs break each other and tests fail at random.
- The `lzo` and `lzma2` tests of the input are pending when `lzop` or `xz` is not installed.
- Do not invent parameters. Check the `config_param` and `config_section` declarations under `lib/`. If the documentation differs from the code, follow the code and report the difference.

## Conventions

- Every commit needs a DCO sign-off. Always commit with `git commit -s`. The `DCO` check of a pull request fails without it, and a `Signed-off-by` line in the pull request description does not count. To add the missing lines, run `git rebase --signoff <base branch>` and push again.
- Keep each pull request focused on one problem or feature. Do not add unrelated log messages, refactoring or reformatting.
- Keep existing configurations working as before. This includes the keys, the content and the metadata of the uploaded objects. If a change in their behavior is unavoidable, explain it in the pull request.
- The gemspec allows old versions of `fluentd` and the AWS SDK, but CI tests only recent ones. Before you use a newer API, check that the allowed versions have it.
- With `compress gzip` or `compress zstd` in `<buffer>`, the file of a chunk holds compressed data. Test a change to a compressor with memory and file buffers, with and without compression.
- `Compressor#compress` must not close `tmp`. The output rewinds and uploads it after the call.
- The input deletes the SQS message when an error is in `UNRECOVERABLE_ERRORS`, and keeps it for a retry otherwise. Choose the error class with this in mind. A wrong one loses data or retries forever.
- Add `secret: true` to a parameter that can hold a credential, and do not write credentials to logs.
- Add or update tests for behavior changes. A new test must fail without your change.
- Most tests in `test/test_out_s3.rb` use rr doubles, and they pass even if nothing is uploaded. To test an upload, use `Aws::S3::Client.new(stub_responses: true)` and check its `api_requests`.
- Update `docs/` when you add a parameter or change what users see.
- Do not change `ChangeLog` or `VERSION`. They are updated at release time.

## Issues and pull requests

- Report a bug only after you reproduce it. Include a minimal configuration, the steps and the actual output. Remove credentials and other secrets from them.
- Blank issues are disabled. Use `.github/ISSUE_TEMPLATE/bug_report.yaml` or `.github/ISSUE_TEMPLATE/feature_request.yaml` and answer every required field.
- `gh issue create --body` skips these forms. Write the field names of the form as headings in the body, for example `### Describe the bug` and `### To Reproduce`.
- Questions belong in [Discussions](https://github.com/fluent/fluentd/discussions), not in issues.
- In a pull request, explain why the change is needed and how it solves the problem. Describe only what the final diff does.
