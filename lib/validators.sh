#!/usr/bin/env bash

_validate_db_name() {
    local name="$1"

    if [[ -z "$name" ]]; then
        printf 'Error: Database name cannot be empty.\n' >&2
        return 1
    fi

    if ! is_valid_name "$name"; then
        printf 'Error: Invalid name "%s". Use only letters, digits, and underscore (_).\n' "$name" >&2
        return 1
    fi

    return 0
}

is_valid_name() {
    local name="${1-}"
    [[ "$name" =~ ^[A-Za-z0-9_]+$ ]]
}


is_valid_type() {
    local type="${1-}"
    [[ "$type" == "int" || "$type" == "string" ]]
}


is_int() {
    local val="${1-}"
    [[ "$val" =~ ^-?[0-9]+$ ]]
}


is_valid_string() {
    local val="${1-}"
    local delim="${DELIM:-|}"

    [[ -n "$val" ]] || return 1
    [[ "$val" =~ [^[:space:]] ]] || return 1
    [[ "$val" != *"$delim"* ]] || return 1
    [[ "$val" != *$'\n'* && "$val" != *$'\r'* ]] || return 1
    return 0
}