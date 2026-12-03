# Scheduled search

Searches that repeat themselves in several search engines and mail you what they find, running serverless on AWS. Each search has a query, its engines, the region and period of the results, a schedule, the address of the digest and, if you like, a short AI digest by a model of Amazon Bedrock. By default a digest carries only what earlier digests did not; with nothing new there is no mail.

Everything is Terraform and AWS managed services: no third-party API, no API keys, no servers. Nothing runs between the scheduled searches and page views, so an installation costs cents a month (see [Cost](#cost)).

## Demo

**<https://dez6kwn58upj9.cloudfront.net>**

Sign in with `demo@example.com` / `Demo-Password-1` (the fields are filled in for you).

The demo has **no mail**: it never sends a single message. Everything else works, on real search engines: create, edit, switch off and delete searches, preview what the engines find now, run a search now and read its results and AI digest in its history, turn on the combined digest, switch the language. The demo user is an administrator, so the users and the proxies are there to look at; changing them is not. The demo is public and goes back to its initial state **six hours after the first change** (a demo nobody changes is not reset): searches, their history and the settings are wiped, the examples of [`seed/seed.json`](seed/seed.json) are written again, the demo password is put back and any other user is deleted. Changing the password and two-factor authentication are hidden in the demo, so no visitor can lock the others out. The AI digest of the demo has a small monthly limit; once it is spent, runs go on without it until the next month.

## Features

- **Searches**: a query, the engines, the region and period of the results, up to 30 results per engine; only the results not sent before, or all of them; no mail when there is nothing new, if you like.
- **Schedules**: chosen weekdays at an hour, or every 1, 2, 3, 4, 6, 8 or 12 hours, in the time zone of the search.
- **AI digest**: a model of Amazon Bedrock (Amazon Nova 2 Lite by default) writes a few sentences and a list of the findings above the results, with your wishes ("only prices", "no reviews") and a monthly spending limit.
- **Combined digest**: all searches of a user in one message on one schedule, a section per search with its own AI digest.
- **Run now, preview, history**: a run with mail outside the schedule; what the engines find now, without mail; the runs of the last 90 days with their results and digests; forgetting what was sent.
- **Administrators**: the searches of every user, and the accounts — invite, new temporary password, reset of two-factor sign-in, disable, administrator role, delete.
- **Proxies** for engines that turn programs away (DuckDuckGo, Brave Search): a list of SOCKS and HTTP proxies tried in turn when the direct request fails.
- **Version**: Settings → Version shows the version of the site and the releases of this repository that came after it.
- **Account**: two-factor authentication with an authenticator app (TOTP), password change; interface, mail and AI digest in English, Russian, French and Italian.

## How it works

```mermaid
flowchart LR
  B[Browser] --> CF[CloudFront]
  CF -->|page| WEB[(S3: page)]
  CF -->|/api/*| API[API Gateway] --> L[Lambda]
  B -->|sign in| COG[Cognito]
  EB[EventBridge, every tick_minutes] -->|tick| L
  L -->|one invocation per due search| L
  L <--> DB[(DynamoDB)]
  L -->|RSS, HTML| SE[Search engines]
  L -->|Converse| BR[Amazon Bedrock]
  L -->|SendEmail| SES[SES]
  EB2[EventBridge Scheduler, demo only, after a change] --> R[Lambda: reset]
```

| Part | Service |
| --- | --- |
| Page | S3 + CloudFront, on its own domain or on the `*.cloudfront.net` address |
| Sign-in | Cognito user pool, no self sign-up, optional TOTP; group `admins` |
| API | API Gateway HTTP API with a Cognito JWT authorizer, Lambda `lambda/search.py` (Python, arm64) |
| Schedule | EventBridge `rate(tick_minutes)` wakes the same Lambda: it sends the mail whose time has come and starts the next collection of the queue; the sparse index `due` of the table lists the mail of the next hours |
| Engines | `lambda/engines.py`: RSS and HTML pages, read as a browser without JavaScript reads them |
| Data | DynamoDB on demand, one table: searches, what they sent, their history, combined digests, settings, the month's AI spend |
| Mail | SES, with a configuration set that counts opens and leaves links alone (mail only) |
| AI digest | Amazon Bedrock, Converse API |
| Demo reset | Lambda `lambda/reset.py`, a one-off EventBridge Scheduler schedule that the first change makes |

### Schedule and queue

The time of a schedule is the time of its mail. The results are collected ahead of it, through a queue, and at that time the mail only goes out:

- every `tick_minutes` (5 by default) EventBridge wakes the Lambda, which looks at the mail of the next `collect_lead_minutes` (180 by default, three hours) in the sparse index `due`;
- a search joins the queue no earlier than `collect_lead_minutes` before its mail and not before its previous mail went out (`collect_after`), so that what that mail carried counts as sent;
- a tick starts at most one collection, the one whose mail is due first, and none while another is under way: the engines hear from one search at a time, at least `tick_minutes` apart. The collection runs in an invocation of its own and keeps the new results and the AI digest in `sk = REPORT#<id>`; the page shows "results collected …";
- when every engine fails and the mail is at least 30 minutes off, the search is collected again in 30 minutes (`retry_after`); a collection that has not finished in 15 minutes is taken for lost and started again;
- at the time of the mail the tick moves `next_run` on with a conditional write (so a mail never goes twice, even when ticks overlap) and sends what was collected, less what Run now has sent since; the engines and the model are not asked again. A search not collected by then holds its mail back until it is, two hours at most; after that the mail is skipped and the history says "not collected in time".

A change of the query, engines, region, period, number of results, language or AI sends the search back to the queue. Run now collects and sends at once, past the queue, and also sends the search back to it. The queue is shared by all users: one collection per tick fits `collect_lead_minutes / tick_minutes` searches per time of mail (36 by default); beyond that, mail goes out later, as it is collected.

### Search engines

None of the big engines has a free search API any more, so each one is read the way a browser without JavaScript reads it:

| Engine | How it is read |
| --- | --- |
| Google News | RSS `news.google.com/rss/search`; the period as `when:1d/7d/30d` in the query |
| Bing News | RSS `bing.com/news/search?format=rss`; links freed of Bing's click counter |
| Yahoo | HTML results of `search.yahoo.com` (the Bing index) |
| DuckDuckGo | HTML version `html.duckduckgo.com`; without a proxy it usually answers with a captcha |
| Brave Search | HTML results of `search.brave.com`, an index of its own; without a proxy it usually answers 429 |

Google News, Bing News and Yahoo are the defaults of a new search; DuckDuckGo and Brave join them once a proxy serves them. Google's web results are left out on purpose (google.com serves none without JavaScript and turns cloud addresses away, and its Programmable Search API takes no new customers), and so are Bing's (unrelated to the query when a program asks; Yahoo shows the Bing index).

Engines do not like several requests at once from one address, so the requests to one engine wait in a queue with a pause after each other, while different engines are asked at the same time. A failed connection, a timeout, HTTP 429 or 5xx is tried again twice. An engine may change its page or refuse an AWS address at any time; the digest and the history then name the engine that failed, and the results of the others still go out. Results found by several engines come once, with all of them; addresses that differ only by `www.`, the scheme, a `#fragment`, `utm_*` parameters or a closing `/` count as one.

### Proxies

DuckDuckGo and Brave Search answer programs with a captcha or HTTP 429, and not only from AWS. An administrator lists proxies in Settings → Proxy, one per line: `socks5h://user:password@host:port`, `user:password@host:port`, `host:port:user:password` or `host:port` (`socks5h` resolves site names on the proxy, `socks5` here; `socks4`, `http` and `https` work too). The engines checked there are asked directly first (unless turned off), then through the proxies in the order of the list, each when the one before fails, whatever the error. A warm function remembers the channel that worked and starts with it; one that failed rests for 10 minutes. A search tries at most 3 channels, a preview 2. Passwords never leave the function. A proxy is an outside service; an address in an AWS data centre is no better than Lambda's own, so it takes a residential or mobile one.

### AI digest

A search with the AI digest on sends its new results (up to 60, with titles, links and snippets) to a model of Amazon Bedrock through the Converse API. The model is one variable, `ai_model` — the inference profile `eu.amazon.nova-2-lite-v1:0` by default, which keeps the requests in EU Regions; Converse is the same for every model of Bedrock. The results are passed as untrusted data, not as instructions. The month's spend is counted in DynamoDB from the tokens of every answer, at `ai_price_per_mtok`, and the digest stops at `ai_monthly_limit_usd` until the next month; Settings → AI shows it. A third-party model from AWS Marketplace also needs `ai_marketplace_product_id`.

## Use the module

The root of this repository is the module, published in the Terraform Registry as [`Tozapid/search-serverless/aws`](https://registry.terraform.io/modules/Tozapid/search-serverless/aws). It makes no providers: the caller passes `aws` (the region of everything but CloudFront) and `aws.global` (`us-east-1`, CloudFront and its certificate). Every release of [`CHANGELOG.md`](CHANGELOG.md) is a tag `vX.Y.Z` and that version (`X.Y.Z`) of the module in the Registry; a site takes a newer version by a newer `version`, and Settings → Version shows the version of the module and the releases after it.

```hcl
module "search" {
  source  = "Tozapid/search-serverless/aws"
  version = "1.5.2"

  providers = {
    aws        = aws
    aws.global = aws.global
  }

  name              = "search"
  domain_name       = "search.example.com"
  route53_zone_name = "example.com"
  admin_email       = "you@example.com"
  sender_address    = "search@example.com"
}
```

[`examples/production/main.tf`](examples/production/main.tf) is that with its providers and backend. The inputs:

| Variable | Default | What it is |
| --- | --- | --- |
| `name` | — | Prefix of every resource name; the page bucket adds the account id |
| `admin_email` | — | The first user, an administrator |
| `admin_password` | `""` | Its permanent password; empty: Cognito mails a temporary one |
| `domain_name`, `route53_zone_name` | `""` | The page's name and its public Route 53 zone; empty: the `*.cloudfront.net` address (a zone left empty with a domain: the records by hand, see below) |
| `sender_address` | `""` | From address of the digests, on a domain verified in SES; empty: no mail, a run keeps its results in the history |
| `totp_issuer` | `""` | Name of the site in an authenticator app; empty: Search and the host of the page |
| `demo` | `false` | Public demo: the sign-in published and filled in, no password change or two-factor authentication, read-only administration |
| `reset_delay_hours` | `0` | Hours after the first change that the demo is reset (`6` there); `0`: no reset |
| `access_logs_bucket` | `""` | Bucket of the access logs (see [Access logs](#access-logs)) |
| `max_searches_per_user`, `tick_minutes`, `collect_lead_minutes` | `10`, `5`, `180` | Searches per user, the schedule and the queue |
| `ai_enabled`, `ai_model`, `ai_monthly_limit_usd` and the other `ai_*` | see `variables.tf` | The AI digest and its monthly limit |
| `releases_repository` | `Tozapid/terraform-aws-search-serverless` | The releases Settings → Version compares with |

The zip of the function and its layer are built at plan time in `.build/` of the root module, not of the module: a CI that carries what a plan makes to its apply leaves `.terraform/`, where a module fetched from git lives, behind. The runner needs `python3` and access to PyPI for the layer.

Steps to production:

1. Pick a fresh `name` (and state key): production is a separate deployment, not a change of the demo.
2. Verify the domain of `sender_address` in SES in the same region (DKIM; a custom MAIL FROM helps); the plan stops while it is not verified. While the SES account is in the sandbox, digests reach only verified addresses: the page shows it and verifies an address on request. Request production access in the SES console to lift it.
3. With `route53_zone_name` the module validates the certificate and writes the alias records. Without it, the first apply waits for the certificate: add the records of the output `certificate_validation_records` at your DNS host while it waits, then a CNAME from `domain_name` to the output `cloudfront_url`.
4. Sign in with the temporary password Cognito mails to `admin_email`. Invite the others in Settings → Users.

### The demo

[`demo/`](demo) is the root module of the public demo: the module from `../` with `demo = true`, the published sign-in, the reset six hours after a change and no domain, so it answers at its CloudFront address and touches no DNS; it has no sender address, so nothing is made in SES and a run does everything but send (its status is "collected, no mail"); the reset keeps the month's AI spend, so the limit holds; point-in-time recovery is off, and the page bucket goes with its content on `terraform destroy`.

## Deploy

### What you need

1. An S3 bucket for Terraform state (the S3 backend with the native lockfile, Terraform 1.10+).
2. The GitHub OIDC provider in the AWS account and a role for this repository that trusts only jobs of the GitHub environment `demo`. Its permissions: everything named with the `name` prefix (`s3:*` on `arn:aws:s3:::search-serverless-*`, the table, functions and Lambda layers, roles with `iam:PassRole`, log groups, SSM parameters, EventBridge rules), API Gateway, Cognito and CloudFront (their ids are generated), log delivery for API access logs, and the state objects under the state key prefix. The demo needs no SES, ACM or Route 53; production adds them.
3. In the GitHub repository: the environment `demo`, and the variables `AWS_ROLE_ARN` (the role) and `TF_STATE_BUCKET` (the state bucket). There are no secrets. Optionally `ACCESS_LOGS_BUCKET`: the CI passes it as `access_logs_bucket`, and the CloudFront access logs of the site go there (see [Access logs](#access-logs)); the role then also needs log delivery in `us-east-1` (`logs:PutDeliverySource`, `PutDeliveryDestination`, `CreateDelivery` and their `Get`/`Delete`/`Describe` on names with the prefix) and `s3:GetBucketPolicy` on that bucket.
4. Python 3 with pip (or the venv module) and access to PyPI where Terraform plans: `lambda/build_layer.py` fetches the wheels of `lambda/requirements.txt` (`tzdata` for the time zones, `PySocks` for SOCKS proxies) for Linux arm64 into `.build/layer`.
5. Amazon Bedrock in the account: Amazon's own models such as Nova need no subscription.

### GitHub Actions

[`.github/workflows/terraform.yml`](.github/workflows/terraform.yml) only calls the shared workflow of [Tozapid/demo-ci-cd-skeleton](https://github.com/Tozapid/demo-ci-cd-skeleton), with `working_directory: demo`:

- every push and pull request: `terraform fmt` and `terraform validate` of `demo/`, and with it of the module; the Lambda tests; the page's syntax check;
- pull requests from this repository: `terraform plan` in the environment `demo`;
- a preview of a pull request, by hand: Run workflow with `preview` = its number deploys its last push once more as `search-serverless-pr<number>`, with its own state, and comments the address on it; it is destroyed when the pull request is merged or closed, by hand (`destroy`), or by the daily sweep, which also takes those not deployed for a week;
- a push to `main` or a manual run: plan and apply in the environment `demo`. The job stops if the plan would destroy or replace a bucket, the table or the user pool. A manual run from another branch deploys that branch over the same site until `main` is deployed again;
- after `main` is deployed: the tag and the GitHub release of the newest `CHANGELOG.md` entry, once. Every version is a tag the sites pin the module to.

The jobs get AWS credentials from GitHub's OIDC token: no AWS key is stored anywhere.

### Versions and releases

Every entry of [`CHANGELOG.md`](CHANGELOG.md) starts with its version, optionally followed by a date or a title (`## v0.2.0`, `## v0.2.0 — 2026-11-01`), with the changes under `### Added`, `### Changed`, `### Fixed` and `### Security`, newest first. A site takes its version from the newest entry of the module it runs, and the release job makes it a tag and a GitHub release. A change that a site has to take over is a new entry, and so a new tag. Settings → Version reads the releases of `releases_repository` and shows those after the version of the site.

### From a workstation

```bash
cd demo
terraform init \
  -backend-config="bucket=<state bucket>" \
  -backend-config="key=terraform-aws-search-serverless/terraform.tfstate" \
  -backend-config="region=eu-central-1"
terraform apply
```

## Access logs

Off by default. With `access_logs_bucket` set (the repository variable `ACCESS_LOGS_BUCKET` in CI), `access-logs.tf` turns on the standard logs (v2) of CloudFront: CloudWatch delivers a gzipped JSON line per request from `us-east-1` to `cloudfront/<name>/<yyyy>/<MM>/<dd>/` of that bucket, at no charge for the delivery to S3. A line holds the date and time, the address and country of the viewer, the method, path, status, bytes, time taken, referrer, user agent, cache result and host.

The bucket is yours, in the same account: its policy has to let `delivery.logs.amazonaws.com` put objects under `cloudfront/` (and read the bucket ACL), conditioned on the account. [terraform-aws-account-serverless](https://github.com/Tozapid/terraform-aws-account-serverless) reads such a bucket and shows the traffic of each site.

## Access and security

- `/api/*` takes only a Cognito token (JWT authorizer); the Lambda also wants a verified email in it, and users cannot change their email (the client writes `locale` only).
- Each user sees and changes only their own searches. Administrators are the members of the Cognito group `admins`, read from the `cognito:groups` claim of the token.
- The page bucket is private, read only by the distribution; responses of `/api/*` are never cached.
- The page builds its DOM itself and its content security policy allows scripts only from itself and two pinned jsDelivr packages with subresource integrity.
- The Lambda may send mail only from `sender_address`, and call only the inference profile of `ai_model` and its model.
- Proxy passwords stay in the table and never go back to the page.

## Tests

```bash
cd lambda && python3 -m unittest -v search_test reset_test
```

The tests use no network: the engines, DynamoDB, SES, Lambda, Cognito and Bedrock are faked. A request through SOCKS5 with a password is checked against a local server when PySocks is installed (`pip install -r lambda/requirements.txt`). The reset is tested end to end through the API, and every example of `seed/seed.json` must pass the checks of the page.

## Cost

| Service | Test environment (demo) | Production, light use* |
| --- | --- | --- |
| Lambda, EventBridge, API Gateway, Cognito, CloudFront | free allowances | free allowances |
| DynamoDB on demand, S3, CloudWatch Logs | a few cents | a few cents |
| SES | — | $0.10 per 1,000 messages |
| Bedrock (Nova 2 Lite), a digest ≈ 4,000 input and 500 output tokens ≈ $0.003 | at most `ai_monthly_limit_usd` ($0.20) | ≈ $0.08 per search with a daily digest |
| **Total** | **≈ $0.25 a month** | **under $1 a month** |

\* A handful of users, a few daily searches with the AI digest. A WAF web ACL is left out on purpose: it alone would cost about $5–6 a month. Prices change; check the AWS pricing pages for your region.

## Repository

| Path | What it is |
| --- | --- |
| `lambda.tf`, `iam.tf`, `lambda/search.py` | The function of the API, the tick and the runs, its permissions and code |
| `lambda/engines.py` | Reading the search engines, the queue and the proxies |
| `lambda/build_layer.py`, `lambda/requirements.txt` | The layer with `tzdata` and `PySocks`, built while planning |
| `apigateway.tf`, `cognito.tf` | The API and the users |
| `dynamodb.tf`, `s3.tf` | The table and the page bucket |
| `cloudfront.tf`, `dns.tf`, `web.tf`, `web/` | The distribution, the domain, the page and its translations (`i18n.js`) |
| `ses.tf` | The SES configuration set of the digests (mail only) |
| `reset.tf`, `lambda/reset.py`, `seed/seed.json` | The reset of the demo and its examples |
| `main.tf`, `terraform.tf`, `variables.tf`, `outputs.tf` | The module: its providers (`aws`, `aws.global`), inputs and outputs |
| `demo/` | The public demo, a call of the module, and the moves of its state |
| `examples/production/` | A starting point for production |

## Limitations

- Engines can change their pages or refuse cloud addresses at any time; there is no official API behind any of them.
- Times a stopped function missed are not caught up, and a failed run is not retried, so that no digest goes out twice.
- Two-factor authentication is TOTP only; a lost authenticator is reset by an administrator or in the Cognito console.

## License

[MIT](LICENSE)
