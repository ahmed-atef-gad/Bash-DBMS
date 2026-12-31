#!/usr/bin/env bash


_print_type_error() {
    local type="$1" val="$2"
    local delim="${DELIM:-|}"

    if [[ "$type" == "string" ]]; then
        printf 'Error: Invalid string (cannot be empty, whitespace-only, contain "%s", or line breaks).\n' "$delim" >&2
    else
        printf 'Error: "%s" is not a valid %s.\n' "$val" "$type" >&2
    fi
}


list_tables() {
    local db="${1%/}"
    local entry name
    local -a tables=()

    check_db_dir "$db" || return 1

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

    check_db_dir "$db" || return 1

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
    local table

    check_db_dir "$db" || return 1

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

    confirm "Permanently delete table '${table}' and all its data?" || {
        printf 'Operation cancelled. Table "%s" was kept.\n' "$table"
        return 0
    }

    if rm -- "${db}/${table}" "${db}/.${table}.meta"; then
        printf 'Success: Table "%s" dropped.\n' "$table"
        return 0
    fi

    printf 'Error: Failed to completely drop table "%s".\n' "$table" >&2
    return 1
}


insert_row() {
    if (( $# < 2 )); then
        printf 'Error: Usage: insert_row <db_path> <table> <values...>\n' >&2
        return 1
    fi

    local db="${1%/}" table="$2"
    shift 2
    local -a values=("$@") names=() types=()
    local delim="${DELIM:-|}"
    local row="" i

    check_db_dir "$db" || return 1
    load_schema "$db" "$table" || return 1

    if (( ${#values[@]} != ${#names[@]} )); then
        printf 'Error: Expected %d value(s) for table "%s", got %d.\n' \
            "${#names[@]}" "$table" "${#values[@]}" >&2
        return 1
    fi

    for (( i = 0; i < ${#names[@]}; i++ )); do
        if ! value_is_valid "${types[i]}" "${values[i]}"; then
            _print_type_error "${types[i]}" "${values[i]}"
            return 1
        fi
    done

    if pk_exists "$db" "$table" "${values[0]}"; then
        printf 'Error: Primary key %s "%s" already exists in table "%s".\n' \
            "${names[0]}" "${values[0]}" "$table" >&2
        return 1
    fi

    for (( i = 0; i < ${#names[@]}; i++ )); do
        if (( i == 0 )); then
            row="${values[i]}"
        else
            row="${row}${delim}${values[i]}"
        fi
    done

    if printf '%s\n' "$row" >> "${db}/${table}"; then
        return 0
    fi

    printf 'Error: Failed to write row to table "%s".\n' "$table" >&2
    return 1
}


insert_into_table() {
    local db="${1%/}"
    local table prompt val i
    local -a names=() types=() values=()

    check_db_dir "$db" || return 1

    list_tables "$db" || return 0

    printf '\n'
    read -r -p 'Enter table name to insert into: ' table || {
        printf '\nCancelled.\n'
        return 1
    }

    if ! is_valid_name "$table"; then
        printf 'Error: Invalid table name "%s".\n' "$table" >&2
        return 1
    fi

    load_schema "$db" "$table" || return 1

    while true; do
        values=()
        printf '\nInserting into "%s" (%d column(s)). Press Ctrl+D to cancel.\n' \
            "$table" "${#names[@]}"

        for (( i = 0; i < ${#names[@]}; i++ )); do
            if (( i == 0 )); then
                prompt="${names[i]} (${types[i]}) [PK]: "
            else
                prompt="${names[i]} (${types[i]}): "
            fi

            while true; do
                read -r -p "$prompt" val || {
                    printf '\nCancelled. No row was written.\n'
                    return 0
                }

                if ! value_is_valid "${types[i]}" "$val"; then
                    _print_type_error "${types[i]}" "$val"
                    continue
                fi

                if (( i == 0 )) && pk_exists "$db" "$table" "$val"; then
                    printf 'Error: Primary key %s "%s" already exists. Enter a unique value.\n' \
                        "${names[0]}" "$val" >&2
                    continue
                fi

                values+=("$val")
                break
            done
        done

        if insert_row "$db" "$table" "${values[@]}"; then
            printf 'Success: Row inserted into "%s".\n' "$table"
        fi
        _next_step "Insert another row" || return 0
    done
}