#!/usr/bin/env bash
# Shared helpers: table existence, schema, exact PK lookup, table printer.
# Owner: Developer B

: "${DELIM:=|}"   # field delimiter in data files (team contract)

# check_db_dir <dir_path> [label]
check_db_dir() {
    local dir="${1-}" label="${2:-database}"
    if [[ -z "$dir" || ! -d "$dir" ]]; then
        printf 'Error: %s directory does not exist.\n' "$label" >&2
        return 1
    fi
    return 0
}

# table_exists <db_path> <table>
# Verifies safe table name and that both data and .meta are regular non-symlink files.
table_exists() {
    local db="${1%/}" table="${2-}"
    is_valid_name "$table" &&
        [[ -f "$db/$table" && ! -L "$db/$table" && -f "$db/.$table.meta" && ! -L "$db/.$table.meta" ]]
}

# .meta layout: TABLE:name / COLS:n / then one name:type:[PK] line per column
meta_col_names() { awk -F: 'NR > 2 { print $1 }' "${1%/}/.$2.meta"; }
meta_col_types() { awk -F: 'NR > 2 { print $2 }' "${1%/}/.$2.meta"; }
pk_type()        { awk -F: 'NR == 3 { print $2; exit }' "${1%/}/.$2.meta"; }


# load_schema <db_path> <table>   fills the caller's names[] and types[]
load_schema() {
    local db="${1%/}" table="${2-}" meta_file meta_count t

    table_exists "$db" "$table" || {
        printf 'Error: table "%s" does not exist.\n' "$table" >&2
        return 1
    }

    meta_file="${db}/.${table}.meta"
    meta_count="$(awk -F: 'NR == 2 && $1 == "COLS" { print $2; exit }' "$meta_file")"
    if [[ ! "$meta_count" =~ ^[1-9][0-9]*$ ]]; then
        printf 'Error: metadata of "%s" has an invalid column count.\n' "$table" >&2
        return 1
    fi

    mapfile -t names < <(meta_col_names "$db" "$table")
    mapfile -t types < <(meta_col_types "$db" "$table")
    if (( ${#names[@]} != meta_count || ${#types[@]} != meta_count )); then
        printf 'Error: metadata of "%s" is broken.\n' "$table" >&2
        return 1
    fi

    for t in "${types[@]}"; do
        is_valid_type "$t" || {
            printf 'Error: metadata of "%s" has invalid type "%s".\n' "$table" "$t" >&2
            return 1
        }
    done

    return 0
}

# awk code shared by PK lookup and row rewrite. PK and TYPE come from the
# environment (awk -v would mangle backslashes). int keys ignore leading
# zeros (007 is 7). Keys are compared as text, so 1e1 never equals 10.
PK_AWK='
function norm(v) {
    if (ENVIRON["TYPE"] == "int" && v ~ /^-?[0-9]+$/) {
        sub(/^-0+/, "-", v); sub(/^0+/, "", v)
        if (v == "" || v == "-") v = "0"
    }
    return v ""
}
BEGIN { key = norm(ENVIRON["PK"]) }
'

# pk_get_row <db_path> <table> <value>   prints the row; status 1 if none
pk_get_row() {
    local db="${1%/}" table="${2-}" val="${3-}"
    [[ -n "$val" ]] || return 1
    PK=$val TYPE=$(pk_type "$db" "$table") awk -F "$DELIM" "$PK_AWK"'
        norm($1) == key { print; found = 1; exit }
        END { exit !found }' "$db/$table"
}

# pk_exists <db_path> <table> <value>    status 0 if taken (Insert uses this)
pk_exists() { pk_get_row "$@" > /dev/null; }

# print_table <header>   header and the rows on stdin are DELIM-separated
print_table() {
    { printf '%s\n' "$1"; cat; } | awk -F "$DELIM" '
        NR == 1 { cols = NF }
        {
            line[NR] = $0
            for (i = 1; i <= cols; i++)
                if (length($i) > width[i]) width[i] = length($i)
        }
        function border(    i, dashes) {
            for (i = 1; i <= cols; i++) {
                dashes = sprintf("%" (width[i] + 2) "s", "")
                gsub(/ /, "-", dashes)
                printf "+%s", dashes
            }
            print "+"
        }
        function row(text,    i, f) {
            split(text, f, FS)
            for (i = 1; i <= cols; i++) printf "| %-" width[i] "s ", f[i]
            print "|"
        }
        END {
            border(); row(line[1]); border()
            for (r = 2; r <= NR; r++) row(line[r])
            if (NR > 1) border()
        }'
}

# confirm <question>   status 0 only on y/Y
confirm() {
    local answer
    read -r -p "$1 [y/N]: " answer && [[ $answer == [yY] ]]
}

# _next_step <repeat_label>   status 0 to repeat, 1 to return to table menu
_next_step() {
    local again_label=$1 next
    printf '1) %s   2) Back to Table Menu\n' "$again_label"
    while true; do
        read -r -p "Choice: " next || return 1
        case $next in
            1) return 0 ;;
            2) return 1 ;;
            *) echo "Invalid choice. Enter 1 or 2." >&2 ;;
        esac
    done
}