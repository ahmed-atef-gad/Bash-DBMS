#!/usr/bin/env bash

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || {
    printf 'Error: Could not determine script directory.\n' >&2
    exit 1
}
readonly SCRIPT_DIR="$script_dir"
unset script_dir

readonly DB_ROOT="${SCRIPT_DIR}/databases"
mkdir -p -- "$DB_ROOT" || {
    printf 'Error: Could not create databases directory: %s\n' "$DB_ROOT" >&2
    exit 1
}

readonly -a SQL_MODULES=(
    "${SCRIPT_DIR}/lib/validators.sh"
    "${SCRIPT_DIR}/lib/formatters.sh"
    "${SCRIPT_DIR}/lib/db_ops.sh"
    "${SCRIPT_DIR}/lib/table_ops.sh"
    "${SCRIPT_DIR}/lib/crud_ops.sh"
)

for module in "${SQL_MODULES[@]}"; do
    if [[ ! -f "$module" ]]; then
        printf 'Error: Missing module file: %s\n' "$module" >&2
        exit 1
    fi
    # shellcheck disable=SC1090
    source "$module" || {
        printf 'Error: Failed to load module: %s\n' "$module" >&2
        exit 1
    }
done
unset module

# connect_db validates the DB directory & symlinks, then invokes db_menu.
# Overriding db_menu captures the validated path without duplicating checks.
db_menu() { ACTIVE_DB="$1"; }

ACTIVE_DB=""
IS_TTY=0
[[ -t 0 ]] && IS_TTY=1

# ---------------- parsing helpers ----------------

# _trim <str>   prints string with leading and trailing whitespace removed
_trim() {
    local s="${1-}"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# _split_outside_quotes <text> <delim_char>   fills caller's parts[] array
# Returns 1 if an unclosed quote or trailing escape is detected.
_split_outside_quotes() {
    local text="${1-}" delim="$2"
    local len=${#text} i ch quote="" buf="" escaped=0
    parts=()

    for (( i = 0; i < len; i++ )); do
        ch="${text:i:1}"
        if (( escaped )); then
            buf+="$ch"
            escaped=0
            continue
        fi
        if [[ -n "$quote" ]]; then
            if [[ "$ch" == '\' ]]; then
                buf+="$ch"
                escaped=1
            elif [[ "$ch" == "$quote" ]]; then
                buf+="$ch"
                quote=""
            else
                buf+="$ch"
            fi
            continue
        fi
        if [[ "$ch" == "'" || "$ch" == '"' ]]; then
            quote="$ch"
            buf+="$ch"
        elif [[ "$ch" == "$delim" ]]; then
            parts+=("$buf")
            buf=""
        else
            buf+="$ch"
        fi
    done

    if [[ -n "$quote" ]] || (( escaped )); then
        printf 'Error: Unclosed quote or trailing escape in SQL statement.\n' >&2
        return 1
    fi

    parts+=("$buf")
    return 0
}

# _find_kw_outside_quotes <text> <UPPER_KEYWORD>
# Sets caller's kw_pos if found as a standalone word outside quotes; else returns 1.
_find_kw_outside_quotes() {
    local text="${1-}" kw="$2"
    local len=${#text} kw_len=${#kw} i ch quote="" escaped=0
    local upper_chunk prev_ch next_ch

    for (( i = 0; i <= len - kw_len; i++ )); do
        ch="${text:i:1}"
        if (( escaped )); then
            escaped=0
            continue
        fi
        if [[ -n "$quote" ]]; then
            if [[ "$ch" == '\' ]]; then
                escaped=1
            elif [[ "$ch" == "$quote" ]]; then
                quote=""
            fi
            continue
        fi
        if [[ "$ch" == "'" || "$ch" == '"' ]]; then
            quote="$ch"
            continue
        fi

        upper_chunk="${text:i:kw_len}"
        upper_chunk="${upper_chunk^^}"
        if [[ "$upper_chunk" == "$kw" ]]; then
            prev_ch=" "
            next_ch=" "
            (( i > 0 )) && prev_ch="${text:i-1:1}"
            (( i + kw_len < len )) && next_ch="${text:i+kw_len:1}"
            if [[ ! "$prev_ch" =~ [A-Za-z0-9_] && ! "$next_ch" =~ [A-Za-z0-9_] ]]; then
                kw_pos="$i"
                return 0
            fi
        fi
    done

    return 1
}

# _parse_value <raw>   sets caller's parsed_val (unquotes '...' / "..." and unescapes)
_parse_value() {
    local s q len i ch out="" escaped=0
    s="$(_trim "${1-}")"
    len=${#s}

    if (( len >= 2 )) && { [[ "${s:0:1}" == "'" && "${s: -1}" == "'" ]] || [[ "${s:0:1}" == '"' && "${s: -1}" == '"' ]]; }; then
        q="${s:0:1}"
        for (( i = 1; i < len - 1; i++ )); do
            ch="${s:i:1}"
            if (( escaped )); then
                if [[ "$ch" == "$q" || "$ch" == '\' ]]; then
                    out+="$ch"
                else
                    out+='\'$ch
                fi
                escaped=0
            elif [[ "$ch" == '\' ]]; then
                escaped=1
            elif [[ "$ch" == "$q" ]]; then
                printf 'Error: Unexpected quote inside value: %s\n' "$s" >&2
                return 1
            else
                out+="$ch"
            fi
        done
        if (( escaped )); then
            printf 'Error: Trailing escape inside quoted value: %s\n' "$s" >&2
            return 1
        fi
        parsed_val="$out"
        return 0
    fi

    if [[ "$s" == *"'"* || "$s" == *'"'* ]]; then
        printf 'Error: Malformed quotes in value: %s\n' "$s" >&2
        return 1
    fi

    parsed_val="$s"
    return 0
}

# _col_index <col_name>   prints 1-based column index from caller's names[] (case-insensitive)
_col_index() {
    local target="${1,,}" i
    for i in "${!names[@]}"; do
        if [[ "${names[i],,}" == "$target" ]]; then
            printf '%d' "$(( i + 1 ))"
            return 0
        fi
    done
    return 1
}

# _require_db   verifies ACTIVE_DB is set and still exists
_require_db() {
    if [[ -z "$ACTIVE_DB" ]]; then
        printf 'Error: No database selected. Run "USE <database>;" first.\n' >&2
        return 1
    fi
    if ! check_db_dir "$ACTIVE_DB" "Active database"; then
        ACTIVE_DB=""
        return 1
    fi
    return 0
}

# _parse_assignment <expr>   sets caller's assign_col and assign_val (splits on first '=')
_parse_assignment() {
    local expr raw_val parsed_val=""
    expr="$(_trim "${1-}")"
    if [[ "$expr" != *=* ]]; then
        printf 'Error: Expected "column = value", got "%s".\n' "$expr" >&2
        return 1
    fi
    assign_col="$(_trim "${expr%%=*}")"
    raw_val="${expr#*=}"
    if ! is_valid_name "$assign_col"; then
        printf 'Error: Invalid column name "%s".\n' "$assign_col" >&2
        return 1
    fi
    _parse_value "$raw_val" || return 1
    assign_val="$parsed_val"
    return 0
}

# ---------------- SQL command handlers ----------------

sql_help() {
    cat <<'EOF'
Supported SQL commands (keywords are case-insensitive; trailing ';' is optional):

  Database:
    SHOW DATABASES;
    CREATE DATABASE <db>;              (alias: CREATE DB <db>;)
    USE <db>;
    DROP DATABASE <db>;                (alias: DROP DB <db>;)

  Table (after USE <db>):
    SHOW TABLES;
    DESC <table>;                      (alias: DESCRIBE <table>;)
    CREATE TABLE <table> (<col1> <type1> [PRIMARY KEY], <col2> <type2>, ...);
    DROP TABLE <table>;

  Rows (after USE <db>):
    INSERT INTO <table> VALUES (<v1>, <v2>, ...);
    SELECT * FROM <table> [WHERE <col> = <val>];
    SELECT <col1>, <col2> FROM <table> [WHERE <col> = <val>];
    UPDATE <table> SET <col> = <val> WHERE <col> = <val>;
    DELETE FROM <table> WHERE <col> = <val>;

  Other:
    HELP;
    EXIT;                              (alias: QUIT;)

Notes:
  - Column 1 is always the Primary Key (PK); types are "int" or "string".
  - Wrap strings containing spaces, commas, '=', or ';' in single or double quotes.
  - Use \' or \" for literal quotes and \\ for a literal backslash inside quotes.
  - SELECT, UPDATE, and DELETE support filtering by any column in WHERE.
  - Updating the Primary Key is rejected if multiple rows match or if the PK exists.
  - DROP and DELETE ask for confirmation when running interactively (TTY).
EOF
}

sql_use_db() {
    local name prev_db="$ACTIVE_DB"
    name="$(_trim "$1")"
    ACTIVE_DB=""

    if connect_db "$DB_ROOT" <<< "$name" > /dev/null; then
        if [[ -n "$ACTIVE_DB" ]]; then
            printf 'Database changed to "%s".\n' "$(basename -- "$ACTIVE_DB")"
            return 0
        fi
    fi

    ACTIVE_DB="$prev_db"
    return 1
}

sql_drop_db() {
    local name
    name="$(_trim "$1")"
    if ! is_valid_name "$name"; then
        printf 'Error: Invalid database name "%s".\n' "$name" >&2
        return 1
    fi
    if (( IS_TTY )); then
        confirm "Permanently delete database '${name}'?" || {
            printf 'Operation cancelled. Database "%s" was kept.\n' "$name"
            return 0
        }
    fi
    if drop_db "$DB_ROOT" <<< "${name}"$'\n'"y"; then
        if [[ -n "$ACTIVE_DB" && "${ACTIVE_DB##*/}" == "$name" ]]; then
            ACTIVE_DB=""
        fi
        return 0
    fi
    return 1
}

sql_desc_table() {
    local table delim="${DELIM:-|}" i flag
    local -a names=() types=()
    _require_db || return 1
    table="$(_trim "$1")"
    load_schema "$ACTIVE_DB" "$table" || return 1
    {
        for i in "${!names[@]}"; do
            flag=""
            (( i == 0 )) && flag="PK"
            printf '%s%s%s%s%s\n' "${names[i]}" "$delim" "${types[i]}" "$delim" "$flag"
        done
    } | print_table "column${delim}type${delim}key"
}

sql_create_table() {
    local table="$1" body="$2"
    local -a parts=() col_names=() col_types=()
    local -A seen=()
    local entry col_name col_type rest answers i re_col

    _require_db || return 1
    if ! is_valid_name "$table"; then
        printf 'Error: Invalid table name "%s".\n' "$table" >&2
        return 1
    fi
    if [[ -e "${ACTIVE_DB}/${table}" || -L "${ACTIVE_DB}/${table}" || -e "${ACTIVE_DB}/.${table}.meta" || -L "${ACTIVE_DB}/.${table}.meta" ]]; then
        printf 'Error: Table "%s" already exists.\n' "$table" >&2
        return 1
    fi

    _split_outside_quotes "$body" ',' || return 1
    if (( ${#parts[@]} == 0 )); then
        printf 'Error: At least one column definition is required.\n' >&2
        return 1
    fi

    re_col='^([^[:space:]]+)[[:space:]]+([^[:space:]]+)([[:space:]]+(.*))?$'
    for i in "${!parts[@]}"; do
        entry="$(_trim "${parts[i]}")"
        if [[ -z "$entry" ]]; then
            printf 'Error: Empty column definition in CREATE TABLE.\n' >&2
            return 1
        fi
        if [[ "$entry" =~ $re_col ]]; then
            col_name="${BASH_REMATCH[1]}"
            col_type="${BASH_REMATCH[2],,}"
            rest="$(_trim "${BASH_REMATCH[4]-}")"
            rest="${rest^^}"
        else
            printf 'Error: Invalid column definition "%s". Expected "<name> <int|string>".\n' "$entry" >&2
            return 1
        fi

        if ! is_valid_name "$col_name"; then
            printf 'Error: Invalid column name "%s".\n' "$col_name" >&2
            return 1
        fi
        if [[ -n "${seen[${col_name,,}]-}" ]]; then
            printf 'Error: Duplicate column name "%s".\n' "$col_name" >&2
            return 1
        fi
        if ! is_valid_type "$col_type"; then
            printf 'Error: Invalid type "%s" for column "%s". Use "int" or "string".\n' "$col_type" "$col_name" >&2
            return 1
        fi
        if [[ -n "$rest" ]]; then
            if [[ "$rest" == "PK" || "$rest" == "PRIMARY KEY" ]]; then
                if (( i != 0 )); then
                    printf 'Error: Primary key must be Column 1 (got "%s").\n' "$col_name" >&2
                    return 1
                fi
            else
                printf 'Error: Unsupported column constraint "%s" on column "%s".\n' "$rest" "$col_name" >&2
                return 1
            fi
        fi

        seen["${col_name,,}"]=1
        col_names+=("$col_name")
        col_types+=("$col_type")
    done

    answers="${table}"$'\n'"${#col_names[@]}"
    for i in "${!col_names[@]}"; do
        answers+=$'\n'"${col_names[i]}"$'\n'"${col_types[i]}"
    done

    create_table "$ACTIVE_DB" <<< "$answers"
}

sql_drop_table() {
    local table
    _require_db || return 1
    table="$(_trim "$1")"
    if ! table_exists "$ACTIVE_DB" "$table"; then
        printf 'Error: Table "%s" does not exist.\n' "$table" >&2
        return 1
    fi
    if (( IS_TTY )); then
        confirm "Permanently delete table '${table}' and all its data?" || {
            printf 'Operation cancelled. Table "%s" was kept.\n' "$table"
            return 0
        }
    fi
    drop_table "$ACTIVE_DB" <<< "${table}"$'\n'"y"
}

sql_insert() {
    local table="$1" raw_vals="$2"
    local -a parts=() vals=()
    local parsed_val="" item

    _require_db || return 1
    _split_outside_quotes "$raw_vals" ',' || return 1

    for item in "${parts[@]}"; do
        _parse_value "$item" || return 1
        vals+=("$parsed_val")
    done

    if insert_row "$ACTIVE_DB" "$table" "${vals[@]}"; then
        printf 'Success: Row inserted into "%s".\n' "$table"
        return 0
    fi
    return 1
}

sql_select() {
    local body="$1"
    local kw_pos=0 cols_part from_rest table where_part=""
    local col_nums="" fcol="" fval="" assign_col="" assign_val=""
    local -a names=() types=() parts=()
    local item idx

    _require_db || return 1

    if ! _find_kw_outside_quotes "$body" "FROM"; then
        printf 'Error: SELECT statement missing FROM clause.\n' >&2
        return 1
    fi

    cols_part="$(_trim "${body:0:kw_pos}")"
    from_rest="$(_trim "${body:kw_pos+4}")"

    if [[ -z "$cols_part" || -z "$from_rest" ]]; then
        printf 'Error: Syntax: SELECT <*|col1,col2> FROM <table> [WHERE <col> = <val>];\n' >&2
        return 1
    fi

    if _find_kw_outside_quotes "$from_rest" "WHERE"; then
        table="$(_trim "${from_rest:0:kw_pos}")"
        where_part="$(_trim "${from_rest:kw_pos+5}")"
        if [[ -z "$where_part" ]]; then
            printf 'Error: Empty WHERE clause.\n' >&2
            return 1
        fi
    else
        table="$from_rest"
    fi

    if ! is_valid_name "$table"; then
        printf 'Error: Invalid table name "%s".\n' "$table" >&2
        return 1
    fi

    load_schema "$ACTIVE_DB" "$table" || return 1

    if [[ "$cols_part" != "*" ]]; then
        _split_outside_quotes "$cols_part" ',' || return 1
        for item in "${parts[@]}"; do
            item="$(_trim "$item")"
            if ! idx="$(_col_index "$item")"; then
                printf 'Error: Unknown column "%s" in table "%s".\n' "$item" "$table" >&2
                return 1
            fi
            col_nums+="${col_nums:+,}${idx}"
        done
    fi

    if [[ -n "$where_part" ]]; then
        _parse_assignment "$where_part" || return 1
        if ! fcol="$(_col_index "$assign_col")"; then
            printf 'Error: Unknown column "%s" in WHERE clause.\n' "$assign_col" >&2
            return 1
        fi
        fval="$assign_val"
        select_rows "$ACTIVE_DB" "$table" "$col_nums" "$fcol" "$fval"
    else
        select_rows "$ACTIVE_DB" "$table" "$col_nums"
    fi
}

sql_update() {
    local body="$1"
    local kw_pos=0 table set_part where_part
    local assign_col="" assign_val=""
    local target_col target_val filter_col filter_val col_idx fcol_idx
    local -a names=() types=()

    _require_db || return 1

    if ! _find_kw_outside_quotes "$body" "SET"; then
        printf 'Error: UPDATE statement missing SET clause.\n' >&2
        return 1
    fi
    table="$(_trim "${body:0:kw_pos}")"
    body="$(_trim "${body:kw_pos+3}")"

    if ! _find_kw_outside_quotes "$body" "WHERE"; then
        printf 'Error: UPDATE requires a WHERE <col> = <val> clause.\n' >&2
        return 1
    fi
    set_part="$(_trim "${body:0:kw_pos}")"
    where_part="$(_trim "${body:kw_pos+5}")"

    load_schema "$ACTIVE_DB" "$table" || return 1

    _parse_assignment "$set_part" || return 1
    target_col="$assign_col"
    target_val="$assign_val"

    _parse_assignment "$where_part" || return 1
    filter_col="$assign_col"
    filter_val="$assign_val"

    if ! col_idx="$(_col_index "$target_col")"; then
        printf 'Error: Unknown column "%s" in table "%s".\n' "$target_col" "$table" >&2
        return 1
    fi
    if ! fcol_idx="$(_col_index "$filter_col")"; then
        printf 'Error: Unknown column "%s" in WHERE clause.\n' "$filter_col" >&2
        return 1
    fi

    if update_value "$ACTIVE_DB" "$table" "$fcol_idx" "$filter_val" "$col_idx" "$target_val"; then
        printf 'Row(s) updated.\n'
        return 0
    fi
    return 1
}

sql_delete() {
    local body="$1"
    local kw_pos=0 table where_part filter_col filter_val fcol_idx
    local assign_col="" assign_val=""
    local -a names=() types=()

    _require_db || return 1

    if ! _find_kw_outside_quotes "$body" "WHERE"; then
        printf 'Error: DELETE requires a WHERE <col> = <val> clause.\n' >&2
        return 1
    fi
    table="$(_trim "${body:0:kw_pos}")"
    where_part="$(_trim "${body:kw_pos+5}")"

    load_schema "$ACTIVE_DB" "$table" || return 1

    _parse_assignment "$where_part" || return 1
    filter_col="$assign_col"
    filter_val="$assign_val"

    if ! fcol_idx="$(_col_index "$filter_col")"; then
        printf 'Error: Unknown column "%s" in WHERE clause.\n' "$filter_col" >&2
        return 1
    fi

    if (( IS_TTY )); then
        select_rows "$ACTIVE_DB" "$table" "" "$fcol_idx" "$filter_val" || return 1
        confirm "Delete matching row(s)?" || {
            printf 'Cancelled.\n'
            return 0
        }
    fi

    if delete_row "$ACTIVE_DB" "$table" "$fcol_idx" "$filter_val"; then
        printf 'Row(s) deleted.\n'
        return 0
    fi
    return 1
}

# ---------------- dispatcher ----------------

execute_sql() {
    local stmt upper cmd="" arg1="" arg2=""
    local re_show_dbs re_create_db re_drop_db re_use
    local re_create_tbl re_drop_tbl re_desc
    local re_insert re_select re_update re_delete

    stmt="$(_trim "${1-}")"
    [[ -z "$stmt" || "$stmt" == --* ]] && return 0
    upper="${stmt^^}"

    if [[ "$upper" == "HELP" ]]; then
        sql_help; return 0
    elif [[ "$upper" == "EXIT" || "$upper" == "QUIT" || "$stmt" == '\q' ]]; then
        printf 'Goodbye!\n'
        exit 0
    elif [[ "$upper" == "SHOW TABLES" ]]; then
        _require_db && list_tables "$ACTIVE_DB"; return $?
    fi

    re_show_dbs='^SHOW[[:space:]]+(DATABASES|DBS)$'
    re_create_db='^CREATE[[:space:]]+(DATABASE|DB)[[:space:]]+(.*)$'
    re_drop_db='^DROP[[:space:]]+(DATABASE|DB)[[:space:]]+(.*)$'
    re_use='^USE[[:space:]]+(.*)$'
    re_create_tbl='^CREATE[[:space:]]+TABLE[[:space:]]+([^[:space:](]+)[[:space:]]*\((.*)\)$'
    re_drop_tbl='^DROP[[:space:]]+TABLE[[:space:]]+(.*)$'
    re_desc='^DESC(RIBE)?[[:space:]]+(.*)$'
    re_insert='^INSERT[[:space:]]+INTO[[:space:]]+([^[:space:](]+)[[:space:]]+VALUES[[:space:]]*\((.*)\)$'
    re_select='^SELECT[[:space:]]+(.*)$'
    re_update='^UPDATE[[:space:]]+(.*)$'
    re_delete='^DELETE[[:space:]]+FROM[[:space:]]+(.*)$'

    # Temporarily enable nocasematch so BASH_REMATCH captures original case directly
    local had_nocasematch=0
    shopt -q nocasematch && had_nocasematch=1
    shopt -s nocasematch

    if [[ "$stmt" =~ $re_show_dbs ]]; then
        cmd="show_dbs"
    elif [[ "$stmt" =~ $re_create_db ]]; then
        cmd="create_db"; arg1="$(_trim "${BASH_REMATCH[2]}")"
    elif [[ "$stmt" =~ $re_drop_db ]]; then
        cmd="drop_db"; arg1="${BASH_REMATCH[2]}"
    elif [[ "$stmt" =~ $re_use ]]; then
        cmd="use"; arg1="${BASH_REMATCH[1]}"
    elif [[ "$stmt" =~ $re_create_tbl ]]; then
        cmd="create_tbl"; arg1="${BASH_REMATCH[1]}"; arg2="${BASH_REMATCH[2]}"
    elif [[ "$stmt" =~ $re_drop_tbl ]]; then
        cmd="drop_tbl"; arg1="${BASH_REMATCH[1]}"
    elif [[ "$stmt" =~ $re_desc ]]; then
        cmd="desc"; arg1="${BASH_REMATCH[2]}"
    elif [[ "$stmt" =~ $re_insert ]]; then
        cmd="insert"; arg1="${BASH_REMATCH[1]}"; arg2="${BASH_REMATCH[2]}"
    elif [[ "$stmt" =~ $re_select ]]; then
        cmd="select"; arg1="${BASH_REMATCH[1]}"
    elif [[ "$stmt" =~ $re_update ]]; then
        cmd="update"; arg1="${BASH_REMATCH[1]}"
    elif [[ "$stmt" =~ $re_delete ]]; then
        cmd="delete"; arg1="${BASH_REMATCH[1]}"
    fi

    (( had_nocasematch )) || shopt -u nocasematch

    case "$cmd" in
        show_dbs)   list_dbs "$DB_ROOT" ;;
        create_db)  create_db "$DB_ROOT" <<< "$arg1" ;;
        drop_db)    sql_drop_db "$arg1" ;;
        use)        sql_use_db "$arg1" ;;
        create_tbl) sql_create_table "$arg1" "$arg2" ;;
        drop_tbl)   sql_drop_table "$arg1" ;;
        desc)       sql_desc_table "$arg1" ;;
        insert)     sql_insert "$arg1" "$arg2" ;;
        select)     sql_select "$arg1" ;;
        update)     sql_update "$arg1" ;;
        delete)     sql_delete "$arg1" ;;
        *)
            printf 'Error: Unrecognized SQL statement: "%s". Type HELP for syntax.\n' "$stmt" >&2
            return 1
            ;;
    esac
}

run_sql_line() {
    local line="$1" s rc=0
    local -a parts=()
    _split_outside_quotes "$line" ';' || return 1
    for s in "${parts[@]}"; do
        execute_sql "$s" || rc=$?
    done
    return "$rc"
}

main_sql() {
    if (( $# > 0 )); then
        if [[ "$1" == "-c" && $# -eq 2 ]]; then
            IS_TTY=0
            run_sql_line "$2"
            exit $?
        elif [[ "$1" == "-h" || "$1" == "--help" ]]; then
            printf 'Usage: %s [-c "<sql statements>"]\n\n' "${0##*/}"
            sql_help
            exit 0
        else
            printf 'Usage: %s [-c "<sql statements>"]\n' "${0##*/}" >&2
            exit 1
        fi
    fi

    if (( IS_TTY )); then
        printf 'Bash DBMS SQL Mode — type HELP; for syntax, EXIT; to quit.\n'
    fi

    local prompt line
    while true; do
        if [[ -n "$ACTIVE_DB" ]]; then
            prompt="sql(${ACTIVE_DB##*/})> "
        else
            prompt="sql> "
        fi

        if (( IS_TTY )); then
            read -e -r -p "$prompt" line || { printf '\nGoodbye!\n'; break; }
            [[ -n "$line" ]] && history -s -- "$line"
        else
            if ! read -r line && [[ -z "$line" ]]; then break; fi
        fi

        run_sql_line "$line"
    done
}

main_sql "$@"
