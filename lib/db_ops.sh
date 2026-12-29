#!/usr/bin/env bash

if ! declare -F _validate_db_name >/dev/null; then
    source "${SCRIPT_DIR:?SCRIPT_DIR is not set}/lib/validators.sh" || return 1
fi

_check_db_root() {
    local db_root="$1"
    if [[ -z "$db_root" || ! -d "$db_root" ]]; then
        printf 'Error: Databases root directory does not exist.\n' >&2
        return 1
    fi
}

list_dbs() {
    local db_root="$1"

    _check_db_root "$db_root" || return 1

    local entry
    local -a dbs=()

    for entry in "$db_root"/*; do
        [[ -d "$entry" ]] || continue
        dbs+=("$(basename -- "$entry")")
    done

    if (( ${#dbs[@]} == 0 )); then
        printf 'No databases found.\n'
        return 1
    fi

    printf '\nAvailable Databases:\n'
    local i
    for i in "${!dbs[@]}"; do
        printf '  %d) %s\n' "$((i + 1))" "${dbs[i]}"
    done

    return 0
}


create_db() {
    local db_name target
    local db_root="$1"

    _check_db_root "$db_root" || return 1

    read -r -p 'Enter new database name: ' db_name || {
        printf '\nCancelled.\n'
        return 1
    }

    _validate_db_name "$db_name" || return 1

    target="${db_root}/${db_name}"

    if [[ -e "$target" ]]; then
        printf 'Error: Database "%s" already exists.\n' "$db_name" >&2
        return 1
    fi

    if mkdir -- "$target"; then
        printf 'Success: Database "%s" created.\n' "$db_name"
        return 0
    fi

    printf 'Error: Failed to create database "%s".\n' "$db_name" >&2
    return 1
}


drop_db() {
    local db_name target confirm
    local db_root="$1"

    _check_db_root "$db_root" || return 1

    list_dbs "$db_root" || return 0

    printf '\n'
    read -r -p 'Enter database name to drop: ' db_name || {
        printf '\nCancelled.\n'
        return 1
    }

    _validate_db_name "$db_name" || return 1

    target="${db_root}/${db_name}"

    if [[ ! -d "$target" ]]; then
        printf 'Error: Database "%s" does not exist.\n' "$db_name" >&2
        return 1
    fi


    if [[ -L "$target" ]]; then
        printf 'Error: Refusing to drop symlink "%s".\n' "$db_name" >&2
        return 1
    fi

    read -r -p "Are you sure you want to permanently delete '${db_name}'? (y/N): " confirm || {
        printf '\nCancelled.\n'
        return 1
    }

    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        if rm -r -- "$target"; then
            printf 'Success: Database "%s" dropped.\n' "$db_name"
            return 0
        fi
        printf 'Error: Failed to drop database "%s".\n' "$db_name" >&2
        return 1
    fi

    printf 'Operation cancelled. Database "%s" was kept.\n' "$db_name"
    return 0
}


connect_db() {
    local db_name active_db
    local rc=0
    local db_root="$1"

    _check_db_root "$db_root" || return 1

    list_dbs "$db_root" || return 0

    printf '\n'
    read -r -p 'Enter database name to connect: ' db_name || {
        printf '\nCancelled.\n'
        return 1
    }

    _validate_db_name "$db_name" || return 1

    active_db="${db_root}/${db_name}"

    if [[ ! -d "$active_db" ]]; then
        printf 'Error: Database "%s" does not exist.\n' "$db_name" >&2
        return 1
    fi

    if [[ -L "$active_db" ]]; then
        printf 'Error: Refusing to connect to symlink "%s".\n' "$db_name" >&2
        return 1
    fi

    if ! declare -F db_menu >/dev/null; then
        printf 'Error: Menu handler "db_menu" is not loaded (check lib/db_menu.sh).\n' >&2
        unset active_db
        return 1
    fi

    db_menu "$active_db" || rc=$?

    unset active_db
    return "$rc"
}