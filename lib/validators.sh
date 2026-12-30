#!/usr/bin/env bash

: "${DELIM:=|}"   # Field delimiter in data files (team contract)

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


value_is_valid() {
    case "${1-}" in
        int)    is_int "${2-}" ;;
        string) is_valid_string "${2-}" ;;
        *)      return 1 ;;
    esac
}