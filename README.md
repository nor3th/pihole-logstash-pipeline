# Pi-hole Logstash Pipeline

An end-to-end DNS visibility and reliability pipeline built around Pi-hole,
Filebeat, Logstash, Elasticsearch, ElastAlert 2, and Gotify. Beyond parsing raw
dnsmasq messages, it can identify lookups from restricted clients, evaluate those
domains against a reloadable allowlist, and alert when a client requests something
outside policy.

The repository treats detection maintenance as part of the product: synthetic
regression fixtures exercise the grok patterns, malformed or newly observed log
shapes are routed to a dedicated error index, and scheduled health checks detect
parser failures, missing daily ingestion, and Elasticsearch disk pressure.

## Origins and attribution

The initial Logstash configuration base and parsing approach were derived from
[SOF-ELK® Configuration Files](https://github.com/philhagen/sof-elk), created by
Phil Hagen and its contributors and distributed under the GPL-3.0 license. This
project adapts that foundation for Pi-hole DNS processing and adds its own ECS
normalization, restricted-client policy handling, regression tests, ElastAlert
rules, and operational health checks.

## Architecture

```text
Pi-hole log -> Filebeat -> Logstash :5044 -> Elasticsearch -> ElastAlert 2 -> Gotify
               ingest/     parsing/                         alerting/
```

The repository intentionally does not include Elasticsearch or Gotify. Point the
services at existing instances using environment variables.

## Repository layout

- `ingest/` contains a Filebeat example.
- `parsing/` contains Logstash configuration, grok patterns, index mappings,
  example restriction policies, and tests.
- `alerting/` contains ElastAlert 2 configuration, generic rules, and tests.
  Scheduled Elasticsearch and pipeline checks live under `alerting/healthchecks/`.

## Configure

Copy `.env.sample` to `.env` and replace every placeholder. Do not commit
`.env`.

Edit these public example policy files for your own deployment:

- `parsing/custom_config/restricted_clients.yaml`: clients whose DNS requests
  should be checked.
- `parsing/custom_config/restricted_domains.yaml`: allowed domain regexes for
  those clients.

The committed values use RFC 5737/RFC 3849 documentation addresses and reserved
example domains. They do not describe a real network.

## Ingest with Filebeat

Copy `ingest/filebeat.example.yml` into your Filebeat configuration and change
the Pi-hole log path and Logstash hostname. Logstash continues to use the Beats
input on TCP port `5044`. The Filebeat event must contain `type: pihole`.

## Run Logstash

From `parsing/`:

```sh
docker compose --env-file ../.env up -d
```

The Compose file publishes `5044` on all interfaces by default. Set
`LOGSTASH_BEATS_PORT` to choose another host port. Set
`ELASTICSEARCH_HOSTS` to the Logstash-compatible Elasticsearch endpoint, for
example `elasticsearch:9200`.

The parser writes successful events to `pihole-YYYY.MM.dd` and parsing failures
to `error-YYYY.MM.dd`.

## Run ElastAlert

From `alerting/`:

```sh
docker compose --env-file ../.env up -d
```

Set `ES_HOST`, `GOTIFY_URL`, and `GOTIFY_TOKEN` in the root `.env` or
export them in the shell. `GOTIFY_URL` is the hostname and optional port, without
a token. Rules construct the message endpoint from these variables.

Both Compose projects use the Docker network named by `PIPELINE_NETWORK`
(default: `pihole-pipeline`). Create it once if Elasticsearch is already
attached to that external network, or adapt the network section to your
deployment.

## Detection development and tests

The parser is only one part of the detection system. Its error route, regression
fixtures, validation containers, and parsing-error alert form a feedback loop for
keeping detections reliable as Pi-hole and dnsmasq emit new message shapes.

The intended improvement workflow is:

1. ElastAlert's `elastalert-error-index.yaml` rule reports documents written to
   `error-*`.
2. Inspect failures privately and identify the smallest distinct message shape.
3. Write a synthetic equivalent using reserved example domains and documentation
   IP addresses. Never copy the production log line, client address, queried
   domain, hostname, timestamp, or local path into this repository.
4. Add the synthetic line to
   `parsing/tests/sample_logs/synthetic-pihole.log`.
5. Refine `parsing/patterns/dnsmasq` and, when needed, the normalization logic
   in both the production and test pipelines.
6. Run syntax, functional parsing, ElastAlert YAML, and ElastAlert schema tests.
7. Deploy only after the regression fixture passes, then confirm that no new
   documents reach `error-*`.

This makes every parser improvement reproducible without publishing the DNS
activity that originally exposed the gap.

### Logstash syntax validation

```sh
docker compose --env-file .env -f parsing/tests/docker-compose-test.yml up --abort-on-container-exit
```

This runs `logstash -t` against the production pipeline and its mounted patterns,
templates, and public example policies.

### Logstash functional parsing

```sh
docker compose --env-file .env -f parsing/tests/docker-compose-functional-test.yml up --abort-on-container-exit
```

The test pipeline reads the repository-authored synthetic fixture once and exits.
It writes only failures to `parsing/tests/parse_errors/parse_errors.log`. It
detects both ordinary `_grokparsefailure` events and the subtler
`EMPTY_FIELD_BUG` case where a grok expression technically matched but captured
an empty trailing value. Successful runs are silent.

The public fixture contains no lines copied from either source repository and no
production data. Extend it with minimal synthetic cases rather than log exports.

### ElastAlert validation

Check YAML without containers:

```sh
(cd alerting && ./tests/test-yaml-syntax.sh)
```

Validate every rule against ElastAlert 2's actual schema:

```sh
docker compose --env-file .env -f alerting/tests/docker-compose-schema-test.yml up --abort-on-container-exit
```

A separate `alerting/tests/docker-compose-functional-test.yml` runs the rules
against the configured Elasticsearch instance. That test is intentionally not
offline: it verifies real query execution and therefore needs network access to a
safe test cluster. Use non-production test indices where possible.

## Scheduled operational monitoring

The two scripts under `alerting/healthchecks/` complement ElastAlert's
event-driven rules:

- `check-daily-error-index.sh` checks the day's `error-YYYY.MM.dd` index and
  sends a Gotify notification if parser failures exist.
- `check-elasticsearch-health.sh` checks per-node disk allocation and verifies
  that the expected daily `pihole-YYYY.MM.dd` index exists. A missing index
  indicates that ingest, parsing, or Elasticsearch may have stopped working.

Both scripts require `curl` and `jq`. They read endpoints, credentials,
thresholds, and tokens from environment variables; no real infrastructure values
belong in the repository. Create a root-owned file such as
`/etc/pihole-pipeline-monitoring.env`:

```sh
ES_URL=http://elasticsearch:9200
GOTIFY_URL=https://gotify.example.net
GOTIFY_APP_TOKEN=replace-me
DISK_THRESHOLD=90
```

Protect it with `chmod 600`, then add cron entries appropriate for the deployment:

```cron
*/15 * * * * . /etc/pihole-pipeline-monitoring.env && /opt/pihole-logstash-pipeline/alerting/healthchecks/check-elasticsearch-health.sh
55 23 * * * . /etc/pihole-pipeline-monitoring.env && /opt/pihole-logstash-pipeline/alerting/healthchecks/check-daily-error-index.sh
```

The scripts return non-zero when they detect a problem or cannot complete a
check, so cron monitoring can also detect failures independently of Gotify.
Optional `ES_USER` and `ES_PASSWORD` variables enable Elasticsearch basic
authentication. `CHECK_DATE` can override the date during testing.

## Security notes

Keep Gotify tokens, real hosts, client names and addresses, domain policies,
internal DNS suffixes, local filesystem paths, raw DNS logs, and Elasticsearch
credentials out of Git. A public repository also exposes its entire Git history,
so copying a clean working tree is not enough if a secret was ever committed.

## License

This project is distributed under the [GNU General Public License v3.0](LICENSE).
See the origins and attribution section above for the upstream SOF-ELK basis.
