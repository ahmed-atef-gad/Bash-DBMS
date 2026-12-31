#!/usr/bin/env bash
# Layer 3: Select / Delete / Update. Owner: Developer B
# Depends on validators.sh (value_is_valid) and
# formatters.sh (load_schema, pk_get_row, pk_exists, pk_type, PK_AWK, print_table, confirm).
#
# The core functions take arguments and never prompt, so the CLI, GUI and
# SQL mode can all reuse them. The CLI prompts are at the bottom.

# ---------------- core ----------------

# valid_column <number>   checks against the loaded names[]
valid_column() {
    [[ ${1-} =~ ^[1-9][0-9]*$ ]] && (( $1 <= ${#names[@]} ))
}

# select_rows <db> <table> [columns like 1,3 | "" = all] [filter_col] [filter_val]
select_rows() {
    local db=${1%/} table=$2 cols=${3-} filter_col=${4-} filter_val=${5-} header="" rows i
    local -a names types picked
    load_schema "$db" "$table" || return 1

    if [[ -z $cols ]]; then
        for (( i = 1; i <= ${#names[@]}; i++ )); do picked+=("$i"); done
    else
        IFS=, read -r -a picked <<< "$cols"
    fi
    # construct header from picked columns
    for i in "${picked[@]}"; do
        valid_column "$i" || { echo "Error: invalid column '$i'." >&2; return 1; }
        header+=${header:+$DELIM}${names[i-1]}
    done

    if [[ -n $filter_col ]]; then
        if (( $# < 5 )); then
            echo "Error: missing filter value for column '$filter_col'." >&2
            return 1
        fi
        valid_column "$filter_col" || { echo "Error: invalid filter column '$filter_col'." >&2; return 1; }
        if [[ -z $filter_val ]]; then
            echo "No row with ${names[filter_col-1]} = '$filter_val'." >&2
            return 1
        fi
        rows=$(PK=$filter_val TYPE=${types[filter_col-1]} FCOL=$filter_col \
            awk -F "$DELIM" "$PK_AWK"'norm($(ENVIRON["FCOL"] + 0)) == key { print }' "$db/$table")
        if [[ -z $rows ]]; then
            echo "No row with ${names[filter_col-1]} = '$filter_val'." >&2
            return 1
        fi
    else
        rows=$(< "$db/$table")
    fi
    if [[ -z $rows ]]; then
        print_table "$header" < /dev/null
        echo "Table is empty."
        return 0
    fi

    PICK=$(IFS=,; echo "${picked[*]}") awk -F "$DELIM" '
        BEGIN { n = split(ENVIRON["PICK"], c, ",") }
        { out = $(c[1]); for (i = 2; i <= n; i++) out = out FS $(c[i]); print out }
    ' <<< "$rows" | print_table "$header"
}

# rewrite_table <db> <table> <pk> <column> [value]     column 0 removes the row
# Writes a temp file first, so the data file is never truncated in place.
rewrite_table() {
    local db=${1%/} table=$2 file tmp
    file=$db/$table
    tmp=$(mktemp -- "$db/.$table.XXXXXX") || return 1
    if PK=$3 TYPE=$(pk_type "$db" "$table") COL=$4 VAL=${5-} \
        awk -F "$DELIM" -v OFS="$DELIM" "$PK_AWK"'
            norm($1) == key { c = ENVIRON["COL"] + 0; if (c == 0) next; $c = ENVIRON["VAL"] }
            { print }
        ' "$file" > "$tmp" &&
        chmod --reference="$file" "$tmp" &&
        mv -- "$tmp" "$file"
    then
        return 0
    fi
    rm -f -- "$tmp"
    echo "Error: could not write table '$table'." >&2
    return 1
}

# delete_row <db> <table> <pk>
delete_row() {
    local -a names types
    load_schema "$1" "$2" || return 1
    pk_exists "$1" "$2" "$3" || { echo "Error: no row with ${names[0]} = '$3'." >&2; return 1; }
    rewrite_table "$1" "$2" "$3" 0
}

# update_value <db> <table> <pk> <column number> <new value>
update_value() {
    local db=${1%/} table=$2 pk=$3 col=$4 value=${5-} row other
    local -a names types
    load_schema "$db" "$table" || return 1
    row=$(pk_get_row "$db" "$table" "$pk") ||
        { echo "Error: no row with ${names[0]} = '$pk'." >&2; return 1; }
    valid_column "$col" || { echo "Error: invalid column." >&2; return 1; }
    value_is_valid "${types[col-1]}" "$value" ||
        { echo "Error: '$value' is not a valid ${types[col-1]}." >&2; return 1; }
    if (( col == 1 )) && other=$(pk_get_row "$db" "$table" "$value") && [[ $other != "$row" ]]; then
        echo "Error: ${names[0]} '$value' already exists." >&2
        return 1
    fi
    rewrite_table "$db" "$table" "$pk" "$col" "$value"
}

# ---------------- CLI prompts ----------------

ask_table() {   # <db>   fills the caller's table, names[], types[]
    read -r -p "Table name: " table || return 1
    load_schema "$1" "$table"
}

show_columns() {
    local i
    for i in "${!names[@]}"; do
        echo "  $(( i + 1 ))) ${names[i]} (${types[i]})"
    done
}

select_from_table() {
    local db=${1%/} table choice cols="" fcol fval
    local -a names types
    ask_table "$db" || return 1

    while true; do
        printf '\n=== Select from: %s ===\n' "$table"
        echo "1) All rows   2) Select columns / filter   3) Back to Table Menu"
        read -r -p "Choice: " choice || return 0
        case $choice in
            1)  select_rows "$db" "$table" ;;
            2)  show_columns
                read -r -p "Column numbers (e.g. 1,3; blank = all): " cols || return 0
                cols=${cols// /}
                read -r -p "Filter by column number (blank = no filter): " fcol || return 0
                fcol=${fcol// /}
                if [[ -n $fcol ]]; then
                    if valid_column "$fcol"; then
                        read -r -p "${names[fcol-1]} (${types[fcol-1]}): " fval || return 0
                        select_rows "$db" "$table" "$cols" "$fcol" "$fval"
                    else
                        echo "Error: invalid column '$fcol'." >&2
                    fi
                else
                    select_rows "$db" "$table" "$cols"
                fi ;;
            3)  return 0 ;;
            *)  echo "Invalid choice. Enter 1-3." >&2 ;;
        esac
    done
}

delete_from_table() {
    local db=${1%/} table pk
    local -a names types
    ask_table "$db" || return 1

    while true; do
        printf '\n=== Delete from: %s ===\n' "$table"
        read -r -p "${names[0]} of the row to delete: " pk || return 0
        if select_rows "$db" "$table" "" 1 "$pk"; then
            if confirm "Delete this row?"; then
                delete_row "$db" "$table" "$pk" && echo "Row deleted."
            else
                echo "Cancelled."
            fi
        fi
        _next_step "Delete another row" || return 0
    done
}

update_row() {
    local db=${1%/} table pk col value
    local -a names types
    ask_table "$db" || return 1

    while true; do
        printf '\n=== Update table: %s ===\n' "$table"
        read -r -p "${names[0]} of the row to update: " pk || return 0
        if select_rows "$db" "$table" "" 1 "$pk"; then
            show_columns
            read -r -p "Column number to update: " col || return 0
            if valid_column "$col"; then
                read -r -p "New ${names[col-1]} (${types[col-1]}): " value || return 0
                update_value "$db" "$table" "$pk" "$col" "$value" && echo "Row updated."
            else
                echo "Error: invalid column." >&2
            fi
        fi
        _next_step "Update another row" || return 0
    done
}