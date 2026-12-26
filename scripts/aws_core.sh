#!/usr/bin/env bash

# Source guard: prevent double-sourcing errors from readonly re-declaration
[[ -n "${_AWS_FZF_CORE_SOURCED:-}" ]] && return 0
_AWS_FZF_CORE_SOURCED=1

set -euo pipefail

# Force ANSI color output even when stdout is not a TTY (e.g. command substitution, fzf reload)
export CLICOLOR_FORCE=1

# Fzf icon for AWS services
_fzf_icon=" "
# Fzf field separator
_fzf_split="·"

# Tmux-aware execute: use execute-silent in tmux to avoid freezing fzf window
if [[ -n "${TMUX:-}" ]]; then
	_fzf_execute="execute-silent"
else
	_fzf_execute="execute"
fi

# _aws_fzf_options()
#
# Build fzf options array with user-provided flags
#
# DESCRIPTION:
#   Constructs the fzf options array by combining default options with
#   user-provided flags from FZF_AWS_FLAGS environment variable and per-command
#   FZF_AWS_<SERVICE>_<RESOURCE>_OPTS environment variables. This function
#   must be called at runtime (not at source time) to pick up flags set by main().
#
#   Precedence order (last wins):
#   1. Default options (defined in code)
#   2. FZF_AWS_FLAGS (global, set via CLI)
#   3. FZF_AWS_<SERVICE>_<RESOURCE>_OPTS (per-command, highest priority)
#
#   If user flags conflict with defaults (e.g., both specify --height), fzf's
#   last-wins behavior means user flags take precedence.
#
# PARAMETERS:
#   $1 - Optional command identifier (e.g., "SECRET", "S3_BUCKET", "ECS_CLUSTER")
#        Used to lookup per-command environment variable FZF_AWS_${cmd_id}_OPTS
#
# RETURNS:
#   Sets _fzf_options array with merged options
#
# ENVIRONMENT:
#   FZF_AWS_FLAGS - Space-separated string of user fzf flags (set by main entry point)
#   FZF_AWS_<SERVICE>_<RESOURCE>_OPTS - Per-command fzf options (e.g., FZF_AWS_SECRET_OPTS)
#
# EXAMPLE:
#   # Call this before using fzf in any service function
#   _aws_fzf_options "SECRET"
#   echo "$data" | fzf "${_fzf_options[@]}" ...
#
# _split_fzf_opts()
#
# Safely tokenize a shell-quoted option string into an array without eval.
# Supports single quotes, double quotes, and backslash escapes while never
# executing command substitutions or shell metacharacters.
_split_fzf_opts() {
	local input="$1"
	local -n _out="$2"
	_out=()

	local len=${#input}
	local i=0
	local token=""
	local in_token=0
	local quote=""
	local ch
	local bs="\\"

	while ((i < len)); do
		ch="${input:i:1}"
		if [[ -n "$quote" ]]; then
			if [[ "$quote" == "'" ]]; then
				if [[ "$ch" == "'" ]]; then
					quote=""
				else
					token+="$ch"
				fi
			else
				if [[ "$ch" == '"' ]]; then
					quote=""
				elif [[ "$ch" == "$bs" && $((i + 1)) -lt len ]]; then
					i=$((i + 1))
					token+="${input:i:1}"
				else
					token+="$ch"
				fi
			fi
			in_token=1
		else
			case "$ch" in
			"'" | '"')
				quote="$ch"
				in_token=1
				;;
			"$bs")
				if ((i + 1 < len)); then
					i=$((i + 1))
					token+="${input:i:1}"
					in_token=1
				fi
				;;
			$' ' | $'\t' | $'\n')
				if ((in_token)); then
					_out+=("$token")
					token=""
					in_token=0
				fi
				;;
			*)
				token+="$ch"
				in_token=1
				;;
			esac
		fi
		i=$((i + 1))
	done

	if ((in_token)); then
		_out+=("$token")
	fi
}

_aws_fzf_options() {
	local cmd_id="${1:-}"

	# Default fzf options for aws-fzf
	# --no-hscroll keeps every row anchored at column 0 so the fixed-width
	# columns produced by aws_render.awk stay aligned with the header. Without
	# it, fzf scrolls individual matching lines to reveal a match in a far-right
	# column, which slides the left columns off and makes rows look misaligned.
	_fzf_options=(
		--ansi
		--no-hscroll
		--header-lines='1'
		--header-border='sharp'
		--footer-border='sharp'
		--input-border='sharp'
		--color='header:yellow'
		--color='footer:yellow'
		--layout='reverse-list'
		--preview-window='right:40:wrap:hidden:border-top'
	)

	# Add user-provided fzf flags (global)
	if [[ -n "${FZF_AWS_FLAGS:-}" ]]; then
		local user_flags=()
		_split_fzf_opts "$FZF_AWS_FLAGS" user_flags
		_fzf_options+=("${user_flags[@]}")
	fi

	# Add per-command fzf options (highest precedence)
	if [[ -n "$cmd_id" ]]; then
		local var_name="FZF_AWS_${cmd_id}_OPTS"
		local cmd_flags="${!var_name:-}"
		if [[ -n "$cmd_flags" ]]; then
			local cmd_flags_array=()
			_split_fzf_opts "$cmd_flags" cmd_flags_array
			_fzf_options+=("${cmd_flags_array[@]}")
		fi
	fi
}

# aws_core.sh - Shared core utilities for aws-fzf
#
# This file contains shared utility functions used across all AWS service modules.
# Source this file in service command scripts to access common functionality.
#
# USAGE:
#   source "$(dirname "${BASH_SOURCE[0]}")/aws_core.sh"
#
# FUNCTIONS:
#   _get_aws_region()           - Get the current AWS region
#   _get_aws_context()          - Get AWS account ID and region (account_id-region_id)
#   _open_url()                 - Open URL in default browser (cross-platform)
#   _copy_to_clipboard()        - Copy text to clipboard (cross-platform)
#   _parse_duration()           - Parse duration string into seconds

# _get_aws_region()
#
# Get the AWS region for console URLs
#
# DESCRIPTION:
#   Determines the AWS region in the following priority order:
#   1. AWS_REGION environment variable
#   2. AWS_DEFAULT_REGION environment variable
#   3. AWS CLI configured default region
#   4. Fallback to us-east-1
#
# OUTPUT:
#   The AWS region string
#
_get_aws_region() {
	local region="${AWS_REGION:-${AWS_DEFAULT_REGION:-}}"
	if [[ -z "$region" ]]; then
		region="$(aws configure get region 2>/dev/null || true)"
	fi
	echo "${region:-us-east-1}"
}

# _get_aws_context()
#
# Get the AWS account and region context identifier
#
# DESCRIPTION:
#   Returns "${AWS_ACCOUNT_ID}-${AWS_REGION}" (or AWS_DEFAULT_REGION) when both
#   environment variables are set, otherwise falls back to "${AWS_PROFILE:-unknown}".
#
# OUTPUT:
#   String in format "account_id-region_id", profile name, or "unknown"
#
_get_aws_account_id() {
	echo "${AWS_ACCOUNT_ID:-$(aws sts get-caller-identity --query Account --output text 2>/dev/null || echo 'unknown')}"
}

_get_aws_context() {
	local AWS_REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-}}"
	if [ -n "${AWS_ACCOUNT_ID:-}" ] && [ -n "$AWS_REGION" ]; then
		echo "${AWS_ACCOUNT_ID}-${AWS_REGION}"
	else
		echo "${AWS_PROFILE:-unknown}"
	fi
}

# _open_url()
#
# Open a URL in the default browser (cross-platform)
#
# PARAMETERS:
#   $1 - URL to open
#
# DESCRIPTION:
#   Opens the specified URL in the default web browser.
#   Supports macOS (open) and Linux (xdg-open)
#
# RETURNS:
#   0 - Success
#   1 - No suitable browser opener found
#
_open_url() {
	local url="$1"

	if command -v open >/dev/null 2>&1; then
		# macOS
		open "$url"
	elif command -v xdg-open >/dev/null 2>&1; then
		# Linux with xdg-utils
		xdg-open "$url"
	else
		gum log --level error "No suitable browser opener found"
		gum log --level info "Install xdg-utils or use macOS"
		return 1
	fi
}

# _copy_to_clipboard()
#
# Copy text to clipboard (cross-platform)
#
# PARAMETERS:
#   $1 - Text to copy
#   $2 - Description (optional, for confirmation message)
#
# DESCRIPTION:
#   Copies the specified text to the system clipboard.
#   Supports:
#   - macOS: pbcopy
#   - Linux X11: xclip, xsel
#   - Linux Wayland: wl-copy
#
# RETURNS:
#   0 - Success
#   1 - No suitable clipboard tool found
#
# EXAMPLES:
#   _copy_to_clipboard "arn:aws:s3:::my-bucket" "ARN"
#   _copy_to_clipboard "my-bucket" "bucket name"
#
_copy_to_clipboard() {
	local text="$1"
	local description="${2:-text}"

	if command -v pbcopy >/dev/null 2>&1; then
		# macOS
		echo -n "$text" | pbcopy
		gum log --level info "Copied $description to clipboard"
	elif command -v xclip >/dev/null 2>&1; then
		# Linux X11 - xclip
		echo -n "$text" | xclip -selection clipboard
		gum log --level info "Copied $description to clipboard"
	elif command -v xsel >/dev/null 2>&1; then
		# Linux X11 - xsel
		echo -n "$text" | xsel --clipboard --input
		gum log --level info "Copied $description to clipboard"
	elif command -v wl-copy >/dev/null 2>&1; then
		# Linux Wayland
		echo -n "$text" | wl-copy
		gum log --level info "Copied $description to clipboard"
	else
		gum log --level error "No clipboard tool found"
		gum log --level info "Install: pbcopy (macOS), xclip/xsel (X11), or wl-copy (Wayland)"
		return 1
	fi
}

# _parse_duration()
#
# Parse a duration string into seconds
#
# PARAMETERS:
#   $1 - Duration string (e.g., "15s", "2m", "1h", "1d")
#
# DESCRIPTION:
#   Parses a duration string (e.g., "15s" for 15 seconds, "2m" for 2 minutes,
#   "1h" for 1 hour, "1d" for 1 day) and returns the total duration in seconds.
#   Supports seconds (s), minutes (m), hours (h), and days (d).
#
# RETURNS:
#   The duration in seconds if successful.
#   Returns 1 (and no output) if the format is invalid.
#
# EXAMPLES:
#   _parse_duration "30s"  # Returns 30
#   _parse_duration "5m"   # Returns 300
#   _parse_duration "2h"   # Returns 7200
#   _parse_duration "1d"   # Returns 86400
#
_parse_duration() {
	local value
	value=$1

	local num
	local unit

	[[ $value =~ ^([0-9]+)([smhd])$ ]] || return 1
	num=${BASH_REMATCH[1]}
	unit=${BASH_REMATCH[2]}

	case "$unit" in
	s) echo $((num)) ;;
	m) echo $((num * 60)) ;;
	h) echo $((num * 3600)) ;;
	d) echo $((num * 86400)) ;;
	esac
}
