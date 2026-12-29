#!/usr/bin/env bash

_check_db_dir() {
    local db="${1-}"
    if [[ -z "$db" || ! -d "$db" ]]; then
        printf 'Error: Invalid or missing database directory.\n' >&2
        return 1
    fi
    return 0
}

list_tables() {
    local db="${1%/}"
    local entry name
    local -a tables=()

    _check_db_dir "$db" || return 1

    for entry in "$db"/*; do
        [[ -f "$entry" && ! -L "$entry" ]] || continue
        name="$(basename -- "$entry")"
        table_exists "$db" "$name" || continue
        tables+=("$name")
    done

    if (( ${#tables[@]} == 0 )); then
        printf 'No tables found in database "%s".\n' "$(basename -- "$db")"
        return 1
    fi

    printf '\nTables in "%s":\n' "$(basename -- "$db")"
    local i
    for i in "${!tables[@]}"; do
        printf '  %d) %s\n' "$((i + 1))" "${tables[i]}"
    done

    return 0
}


create_table() {
    local db="${1%/}"
    local table num_cols col_name col_type existing dup
    local data_file meta_file tmp_meta
    local -a col_names=() col_types=()
    local i

    _check_db_dir "$db" || return 1

    read -r -p 'Enter new table name: ' table || {
        printf '\nCancelled.\n'
        return 1
    }

    if ! is_valid_name "$table"; then
        printf 'Error: Invalid table name "%s". Use only letters, digits, and underscore (_).\n' "$table" >&2
        return 1
    fi

    data_file="${db}/${table}"
    meta_file="${db}/.${table}.meta"

    if [[ -e "$data_file" || -L "$data_file" || -e "$meta_file" || -L "$meta_file" ]]; then
        printf 'Error: Table "%s" already exists.\n' "$table" >&2
        return 1
    fi

    read -r -p 'Enter number of columns: ' num_cols || {
        printf '\nCancelled.\n'
        return 1
    }


    if [[ ! "$num_cols" =~ ^[1-9][0-9]*$ ]]; then
        printf 'Error: Number of columns must be a positive integer (>= 1).\n' >&2
        return 1
    fi

    printf 'Note: Column 1 is always the Primary Key (PK).\n'

    for (( i = 1; i <= num_cols; i++ )); do
        while true; do
            if (( i == 1 )); then
                read -r -p 'Column 1 (PK) name: ' col_name || {
                    printf '\nCancelled.\n'
                    return 1
                }
            else
                read -r -p "Column ${i} name: " col_name || {
                    printf '\nCancelled.\n'
                    return 1
                }
            fi

            if ! is_valid_name "$col_name"; then
                printf 'Error: Invalid column name. Use only letters, digits, and underscore (_).\n' >&2
                continue
            fi

            dup=0
            for existing in "${col_names[@]}"; do
                if [[ "${existing,,}" == "${col_name,,}" ]]; then
                    dup=1
                    break
                fi
            done
            if (( dup )); then
                printf 'Error: Column "%s" is already defined. Choose a different name.\n' "$col_name" >&2
                continue
            fi

            break
        done

        while true; do
            read -r -p "Column ${i} (${col_name}) type [int/string]: " col_type || {
                printf '\nCancelled.\n'
                return 1
            }
            col_type="${col_type,,}"

            if ! is_valid_type "$col_type"; then
                printf 'Error: Invalid type "%s". Enter "int" or "string".\n' "$col_type" >&2
                continue
            fi

            break
        done

        col_names+=("$col_name")
        col_types+=("$col_type")
    done

    tmp_meta="$(mktemp -- "${db}/.${table}.meta.XXXXXX")" || {
        printf 'Error: Could not create temporary metadata file.\n' >&2
        return 1
    }

    if ! {
        printf 'TABLE:%s\n' "$table"
        printf 'COLS:%d\n' "$num_cols"
        for (( i = 0; i < num_cols; i++ )); do
            if (( i == 0 )); then
                printf '%s:%s:PK\n' "${col_names[i]}" "${col_types[i]}"
            else
                printf '%s:%s:\n' "${col_names[i]}" "${col_types[i]}"
            fi
        done
    } > "$tmp_meta"; then
        rm -f -- "$tmp_meta"
        printf 'Error: Failed to write metadata for table "%s".\n' "$table" >&2
        return 1
    fi

    if ! : > "$data_file"; then
        rm -f -- "$tmp_meta"
        printf 'Error: Failed to create data file for table "%s".\n' "$table" >&2
        return 1
    fi

    if ! mv -- "$tmp_meta" "$meta_file"; then
        rm -f -- "$tmp_meta" "$data_file"
        printf 'Error: Failed to finalize metadata for table "%s".\n' "$table" >&2
        return 1
    fi

    printf 'Success: Table "%s" created with %d column(s).\n' "$table" "$num_cols"
    return 0
}


drop_table() {
    local db="${1%/}"
    local table data_file meta_file

    _check_db_dir "$db" || return 1

    list_tables "$db" || return 0

    printf '\n'
    read -r -p 'Enter table name to drop: ' table || {
        printf '\nCancelled.\n'
        return 1
    }

    if ! is_valid_name "$table"; then
        printf 'Error: Invalid table name "%s".\n' "$table" >&2
        return 1
    fi

    if ! table_exists "$db" "$table"; then
        printf 'Error: Table "%s" does not exist.\n' "$table" >&2
        return 1
    fi

    data_file="${db}/${table}"
    meta_file="${db}/.${table}.meta"

    if [[ -L "$data_file" || -L "$meta_file" ]]; then
        printf 'Error: Refusing to drop symlink for table "%s".\n' "$table" >&2
        return 1
    fi

    confirm "Permanently delete table '${table}' and all its data?" || {
        printf 'Operation cancelled. Table "%s" was kept.\n' "$table"
        return 0
    }

    if rm -- "$data_file" "$meta_file"; then
        printf 'Success: Table "%s" dropped.\n' "$table"
        return 0
    fi

    printf 'Error: Failed to completely drop table "%s".\n' "$table" >&2
    return 1
}