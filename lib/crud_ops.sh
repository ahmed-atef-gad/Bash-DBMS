#!/usr/bin/env bash
# Select / Delete / Update. Owner: Developer B
# Needs formatters.sh, plus is_int and is_valid_string from validators.sh.
#
# The core functions take arguments and never prompt, so the CLI, GUI and
# SQL mode can all reuse them. The CLI prompts are at the bottom.

# ---------------- core ----------------

# load_schema <db> <table>   fills the caller's names[] and types[]
load_schema() {
    table_exists "$1" "$2" || { echo "Error: table '$2' does not exist." >&2; return 1; }
    mapfile -t names < <(meta_col_names "$1" "$2")
    mapfile -t types < <(meta_col_types "$1" "$2")
    (( ${#names[@]} )) || { echo "Error: metadata of '$2' is broken." >&2; return 1; }
}

# valid_column <number>   checks against the loaded names[]
valid_column() {
    [[ $1 =~ ^[1-9][0-9]*$ ]] && (( $1 <= ${#names[@]} ))
}

value_is_valid() {   # <type> <value>   uses Developer A's validators
    case $1 in
        int)    is_int "$2" ;;
        string) is_valid_string "$2" ;;
        *)      return 1 ;;
    esac
}

# select_rows <db> <table> [columns like 1,3 | "" = all] [pk]
select_rows() {
    local db=$1 table=$2 cols=${3-} pk=${4-} header="" rows i
    local -a names types picked
    load_schema "$db" "$table" || return 1

    if [[ -z $cols ]]; then
        for (( i = 1; i <= ${#names[@]}; i++ )); do picked+=("$i"); done
    else
        IFS=, read -r -a picked <<< "$cols"
    fi
    #construct header from picked columns
    for i in "${picked[@]}"; do
        valid_column "$i" || { echo "Error: invalid column '$i'." >&2; return 1; }
        header+=${header:+$DELIM}${names[i-1]}
    done

    if (( $# >= 4 )); then
        rows=$(pk_get_row "$db" "$table" "$pk") ||
            { echo "No row with ${names[0]} = '$pk'." >&2; return 1; }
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
    local file=$1/$2 tmp
    tmp=$(mktemp "$1/.$2.XXXXXX") || return 1
    if PK=$3 TYPE=$(pk_type "$1" "$2") COL=$4 VAL=${5-} \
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
    echo "Error: could not write table '$2'." >&2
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
    local db=$1 table=$2 pk=$3 col=$4 value=${5-} row other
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
    local db=$1 table choice cols pk
    local -a names types
    ask_table "$db" || return 1
    echo "1) All rows   2) Selected columns   3) Row by ${names[0]}"
    read -r -p "Choice: " choice || return 1
    case $choice in
        1)  select_rows "$db" "$table" ;;
        2)  show_columns
            read -r -p "Column numbers (e.g. 1,3): " cols || return 1
            cols=${cols// /}
            [[ -n $cols ]] || { echo "Error: no columns chosen." >&2; return 1; }
            select_rows "$db" "$table" "$cols" ;;
        3)  read -r -p "${names[0]}: " pk || return 1
            select_rows "$db" "$table" "" "$pk" ;;
        *)  echo "Invalid choice." >&2; return 1 ;;
    esac
}

delete_from_table() {
    local db=$1 table pk
    local -a names types
    ask_table "$db" || return 1
    read -r -p "${names[0]} of the row to delete: " pk || return 1
    select_rows "$db" "$table" "" "$pk" || return 1
    confirm "Delete this row?" || { echo "Cancelled."; return 0; }
    delete_row "$db" "$table" "$pk" && echo "Row deleted."
}

update_row() {
    local db=$1 table pk col value
    local -a names types
    ask_table "$db" || return 1
    read -r -p "${names[0]} of the row to update: " pk || return 1
    select_rows "$db" "$table" "" "$pk" || return 1
    show_columns
    read -r -p "Column number to update: " col || return 1
    valid_column "$col" || { echo "Error: invalid column." >&2; return 1; }
    read -r -p "New ${names[col-1]} (${types[col-1]}): " value || return 1
    update_value "$db" "$table" "$pk" "$col" "$value" && echo "Row updated."
}
