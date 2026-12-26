#!/usr/bin/env bash

[ -z "${DEBUG:-}" ] || set -x

set -euo pipefail

# aws_log_cmd - Console view operations for CloudWatch Logs
#
# This executable handles console URL opening for CloudWatch Logs.
#
# USAGE:
#   aws_log_cmd view-group <log-group-name>
#   aws_log_cmd view-stream <log-group-name> <stream-name>
#   aws_log_cmd tail <log-group-name> [stream-name]
#
# DESCRIPTION:
#   Opens CloudWatch Logs resources in the AWS Console with proper URL encoding.

# Source shared core utilities
_aws_log_cmd_source_dir=$(dirname "${BASH_SOURCE[0]}")
# shellcheck source=scripts/aws_core.sh
source "$_aws_log_cmd_source_dir/aws_core.sh"

# _aws_log_view_group()
#
# Open CloudWatch log group in AWS Console
#
# PARAMETERS:
#   $1 - Log group name (required)
#
# DESCRIPTION:
#   Opens the specified log group in the default web browser
#   via the AWS Console URL. Properly encodes special characters
#   in log group names (e.g., /aws/lambda/function-name)
#
_aws_log_view_group() {
	local log_group_name="${1:-}"

	if [ -z "$log_group_name" ]; then
		gum log --level error "Log group name is required"
		exit 1
	fi

	local region
	region=$(_get_aws_region)

	# AWS Console requires double-encoded log group names with $ prefix
	# First URL encode, then replace % with $25
	local encoded_name
	# shellcheck disable=SC2016
	encoded_name=$(printf '%s' "$log_group_name" | jq -sRr @uri | sed 's/%/$25/g')

	_open_url "https://${region}.console.aws.amazon.com/cloudwatch/home?region=${region}#logsV2:log-groups/log-group/${encoded_name}"
}

# _aws_log_tail()
#
# Tail CloudWatch logs for a log group or specific stream
#
# PARAMETERS:
#   <log-group-name> - Log group name (required, positional)
#   [stream-name]    - Optional stream name (positional). If omitted, tails all streams.
#
# DESCRIPTION:
#   Tail CloudWatch logs in real-time.
#   - If stream-name is provided: tails that specific stream
#   - If stream-name is omitted: tails all streams in the log group
#   Exit with Ctrl+C to stop tailing and return.
#
_aws_log_tail() {
	local log_tail_cmd=()
	local log_group_name="${1:-}"
	local log_stream_name="${2:-}"

	log_tail_cmd=(aws logs tail "$log_group_name" --follow --format detailed --no-cli-pager)
	# Add log stream name if provided
	if [ -n "$log_stream_name" ]; then
		log_tail_cmd+=(--log-stream-names "$log_stream_name")
	fi

	exec "${log_tail_cmd[@]}"
}

# _aws_log_read()
#
# List historical CloudWatch log events for a log group or specific stream
#
# PARAMETERS:
#   <log-group-name> - Log group name (required, positional)
#   [stream-name]    - Optional stream name (positional). If omitted, searches all streams.
#
# ENVIRONMENT VARIABLES:
#   FZF_AWS_LOG_HISTORY     - Duration to look back (default: 1h).
#                             Formats: 15m (minutes), 2h (hours), 1d (days)
#
# DESCRIPTION:
#   Retrieves historical CloudWatch logs within a time range.
#   - If stream-name is provided: filters to that specific stream
#   - If stream-name is omitted: searches all streams in the log group
#   Output is piped through jq for formatting and paged using AWS_PAGER.
#
_aws_log_read() {
	local log_tail_cmd=()
	local log_group_name="${1:-}"
	local log_stream_name="${2:-}"
	local log_start_time
	local log_end_time

	# Get time range
	local history="${FZF_AWS_LOG_HISTORY:-1h}"
	local seconds
	seconds=$(_parse_duration "$history")
	if [[ -z "$seconds" ]]; then
		gum log --level error "Invalid format for FZF_AWS_LOG_HISTORY: '$history'"
		gum log --level info "Use format like: 15m (minutes), 2h (hours), 1d (days)"
		exit 1
	fi

	local now
	now=$(date +%s)
	log_end_time=$((now))000
	log_start_time=$(((now - seconds) * 1000))

	log_tail_cmd=(
		aws logs filter-log-events
		--log-group-name "$log_group_name"
		--start-time "$log_start_time"
		--end-time "$log_end_time"
		--limit "${FZF_AWS_LOG_LIMIT:-10000}"
		--output json
		--no-cli-pager
	)

	# Add log stream name if provided
	if [ -n "$log_stream_name" ]; then
		log_tail_cmd+=(--log-stream-names "$log_stream_name")
	fi

	# Execute command and pipe through jq and pager
	"${log_tail_cmd[@]}" | jq -r -f "$_aws_log_cmd_source_dir/aws_log.jq" | gum pager
}

# _aws_log_view_stream()
#
# Open CloudWatch log stream in AWS Console
#
# PARAMETERS:
#   $1 - Log group name (required)
#   $2 - Stream name (required)
#
# DESCRIPTION:
#   Opens the specified log stream in the default web browser
#   via the AWS Console URL. Properly encodes special characters
#   in both log group and stream names.
#
_aws_log_view_stream() {
	local log_group_name="${1:-}"
	local stream_name="${2:-}"

	if [ -z "$log_group_name" ] || [ -z "$stream_name" ]; then
		gum log --level error "Log group name and stream name are required"
		exit 1
	fi

	local region
	region=$(_get_aws_region)

	# AWS Console requires double-encoded names with $ prefix
	# First URL encode, then replace % with $25
	local encoded_group
	# shellcheck disable=SC2016
	encoded_group=$(printf '%s' "$log_group_name" | jq -sRr @uri | sed 's/%/$25/g')

	local encoded_stream
	# shellcheck disable=SC2016
	encoded_stream=$(printf '%s' "$stream_name" | jq -sRr @uri | sed 's/%/$25/g')

	_open_url "https://${region}.console.aws.amazon.com/cloudwatch/home?region=${region}#logsV2:log-groups/log-group/${encoded_group}/log-events/${encoded_stream}"
}

# _aws_log_copy_group_arn()
#
# Copy log group ARN to clipboard
#
# PARAMETERS:
#   $1 - Log group name (required)
#
# DESCRIPTION:
#   Constructs the log group ARN and copies it to the clipboard
#
_aws_log_copy_group_arn() {
	local log_group="${1:-}"

	if [ -z "$log_group" ]; then
		gum log --level error "Log group name is required"
		exit 1
	fi

	local region
	region=$(_get_aws_region)

	local account_id
	account_id=$(_get_aws_account_id)

	local arn="arn:aws:logs:${region}:${account_id}:log-group:${log_group}:*"
	_copy_to_clipboard "$arn" "log group ARN"
}

# _aws_log_copy_group_name()
#
# Copy log group name to clipboard
#
# PARAMETERS:
#   $1 - Log group name (required)
#
# DESCRIPTION:
#   Copies the log group name to the clipboard
#
_aws_log_copy_group_name() {
	local log_group="${1:-}"

	if [ -z "$log_group" ]; then
		gum log --level error "Log group name is required"
		exit 1
	fi

	_copy_to_clipboard "$log_group" "log group name"
}

# _aws_log_copy_stream_name()
#
# Copy log stream name to clipboard
#
# PARAMETERS:
#   $1 - Stream name (required, log group not needed for simple name copy)
#
# DESCRIPTION:
#   Copies the log stream name to the clipboard
#
_aws_log_copy_stream_name() {
	local stream="${1:-}"

	if [ -z "$stream" ]; then
		gum log --level error "Stream name is required"
		exit 1
	fi

	_copy_to_clipboard "$stream" "log stream name"
}

# _aws_log_group_list_cmd()
#
# Fetch and format CloudWatch log groups for fzf display
#
# PARAMETERS:
#   $@ - AWS CLI arguments (--region, --profile, --log-group-name-prefix, etc.)
#
# OUTPUT:
#   Tab-separated formatted list with header
#
# DESCRIPTION:
#   Performs AWS API call to list CloudWatch log groups and formats output
#   for fzf consumption. Can be called as standalone script.
#
_aws_log_group_list_cmd() {
	local list_args=("$@")

	# Define jq formatting
	local group_list_jq='(["NAME", "RETENTION", "STORED BYTES", "CREATED"] | @tsv),
	                     (.logGroups[] | [.logGroupName, (.retentionInDays // "Never expire" | tostring), .storedBytes, (.creationTime / 1000 | strftime("%Y-%m-%d"))] | @tsv)'

	# Fetch and format CloudWatch log groups (without gum spin - caller handles that)
	aws logs describe-log-groups "${list_args[@]}" --output json |
		jq -r "$group_list_jq" | awk -v styles="bold,normal,normal,faint" -f "$_aws_log_cmd_source_dir/aws_render.awk"
}

# _aws_log_stream_list_cmd()
#
# Fetch and format CloudWatch log streams for fzf display
#
# PARAMETERS:
#   $1 - Log group name (required)
#   $@ - Additional AWS CLI arguments (--order-by, --descending, etc.)
#
# OUTPUT:
#   Tab-separated formatted list with header
#
# DESCRIPTION:
#   Performs AWS API call to list CloudWatch log streams and formats output
#   for fzf consumption. Can be called as standalone script.
#
_aws_log_stream_list_cmd() {
	local log_group_name="${1:-}"

	if [ -z "$log_group_name" ]; then
		gum log --level error "Log group name is required"
		exit 1
	fi

	shift
	local list_args=("$@")

	# Define jq formatting for stream list
	local stream_list_jq='(["NAME", "LAST EVENT", "INGESTED"] | @tsv),
	                      (.logStreams[] | [.logStreamName, (if .lastEventTimestamp then (.lastEventTimestamp / 1000 | strftime("%Y-%m-%d %H:%M:%S")) else "N/A" end), (if .lastIngestionTime then (.lastIngestionTime / 1000 | strftime("%Y-%m-%d %H:%M:%S")) else "N/A" end)] | @tsv)'

	# Fetch and format CloudWatch log streams (without gum spin - caller handles that)
	aws logs describe-log-streams --log-group-name "$log_group_name" --order-by LastEventTime --descending --max-items "${FZF_AWS_LOG_MAX_ITEMS:-1000}" "${list_args[@]}" --output json |
		jq -r "$stream_list_jq" | awk -v styles="bold,faint,faint" -f "$_aws_log_cmd_source_dir/aws_render.awk"
}

# _aws_log_group_preview_help()
#
# Display interactive help for log group commands
#
# DESCRIPTION:
#   Shows keyboard shortcuts and available actions in a formatted help panel
#   using gum format with markdown. Designed to be used in fzf preview window.
#
_aws_log_group_preview_help() {
	{
		cat <<'EOF'
| Key | Action |
|-----|--------|
| **`ctrl-r`** | Reload list |
| **`ctrl-o`** | Open in console |
| **`alt-enter`** | List streams |
| **`alt-t`** | Tail logs |
EOF
		if "$_aws_log_cmd_source_dir/aws_tmux_view.sh" available; then
			# shellcheck disable=SC2016
			printf '%s\n' '| **`alt-w`** | Float a live tail |'
		fi
		cat <<'EOF'
| **`alt-l`** | Read logs |
| **`alt-y`** | Copy ARN |
| **`ctrl-y`** | Copy name |
| **`alt-h`** | Toggle help |
| **`ESC`** | Exit |
EOF
	} | gum format
}

# _aws_log_stream_preview_help()
#
# Display interactive help for log stream commands
#
# DESCRIPTION:
#   Shows keyboard shortcuts and available actions in a formatted help panel
#   using gum format with markdown. Designed to be used in fzf preview window.
#
_aws_log_stream_preview_help() {
	{
		cat <<'EOF'
| Key | Action |
|-----|--------|
| **`ctrl-r`** | Reload list |
| **`enter`** | View details |
| **`ctrl-o`** | Open in console |
| **`alt-t`** | Tail logs |
EOF
		if "$_aws_log_cmd_source_dir/aws_tmux_view.sh" available; then
			# shellcheck disable=SC2016
			printf '%s\n' '| **`alt-w`** | Float a live tail |'
		fi
		cat <<'EOF'
| **`alt-l`** | Read logs |
| **`alt-y`** | Copy ARN |
| **`ctrl-y`** | Copy name |
| **`alt-h`** | Toggle help |
| **`ESC`** | Exit |
EOF
	} | gum format
}

# _aws_log_cmd_help()
#
# Display CLI help for CloudWatch Logs commands
#
_aws_log_cmd_help() {
	cat <<'EOF'
aws fzf logs - CloudWatch Logs operations

LISTING:
    aws fzf logs list-groups [aws-cli-args]
    aws fzf logs list-streams <log-group-name> [aws-cli-args]

CONSOLE VIEWS:
    aws fzf logs view-group <log-group-name>
    aws fzf logs view-stream <log-group-name> <stream-name>

LOG OPERATIONS:
    aws fzf logs tail-log <log-group-name> [stream-name]
    aws fzf logs read-log <log-group-name> [stream-name]

CLIPBOARD OPERATIONS:
    aws fzf logs copy-group-arn <log-group-name>
    aws fzf logs copy-group-name <log-group-name>
    aws fzf logs copy-stream-name <stream-name>

DESCRIPTION:
    List commands fetch and format CloudWatch Logs resources for fzf display.
    View and tail CloudWatch Logs resources.
    - list-groups: Fetches and formats log groups for fzf display
    - list-streams: Fetches and formats log streams for fzf display
    - view-group: Opens log group in AWS Console
    - view-stream: Opens log stream in AWS Console
    - tail-log: Streams logs in real-time (exit with Ctrl+C)
                If stream-name omitted: tails all streams in group
                If stream-name provided: tails specific stream
    - read-log: Read historical logs within a time range
                If stream-name omitted: searches all streams in group
                If stream-name provided: filters to specific stream
    - copy-group-arn: Copies log group ARN to clipboard
    - copy-group-name: Copies log group name to clipboard
    - copy-stream-name: Copies stream name to clipboard

EOF
}

# Command router
case "${1:-}" in
list-groups)
	shift
	_aws_log_group_list_cmd "$@"
	;;
preview-help-groups)
	_aws_log_group_preview_help
	;;
list-streams)
	shift
	_aws_log_stream_list_cmd "$@"
	;;
preview-help-streams)
	_aws_log_stream_preview_help
	;;
view-group)
	shift
	_aws_log_view_group "$@"
	;;
view-stream)
	shift
	_aws_log_view_stream "$@"
	;;
tail-log)
	shift
	_aws_log_tail "$@"
	;;
read-log)
	shift
	_aws_log_read "$@"
	;;
copy-group-arn)
	shift
	_aws_log_copy_group_arn "$@"
	;;
copy-group-name)
	shift
	_aws_log_copy_group_name "$@"
	;;
copy-stream-name)
	shift
	_aws_log_copy_stream_name "$@"
	;;
--help | -h | help | "")
	_aws_log_cmd_help
	;;
*)
	gum log --level error "Unknown subcommand '${1:-}'"
	gum log --level info "Usage: aws fzf logs {list-groups|list-streams|view-group|view-stream|tail-log|read-log|copy-*} [args]"
	gum log --level info "Run 'aws fzf logs --help' for more information"
	exit 1
	;;
esac
