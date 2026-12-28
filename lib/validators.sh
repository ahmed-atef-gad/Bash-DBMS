#!/usr/bin/env bash

_validate_db_name() {
    local name="$1"

    if [[ -z "$name" ]]; then
        printf 'Error: Database name cannot be empty.\n' >&2
        return 1
    fi

    if [[ ! "$name" =~ ^[A-Za-z0-9_]+$ ]]; then
        printf 'Error: Invalid name "%s". Use only letters, digits, and underscore (_).\n' "$name" >&2
        return 1
    fi

    return 0
}