#!/usr/bin/env bash
# Bonus: zenity GUI with the same menus as main.sh. Owner: Developer B
# No database logic is copied. Developer A's interactive functions get the
# dialog answers on stdin; Insert/Select/Delete/Update call no-prompt functions.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
DB_ROOT="$SCRIPT_DIR/databases"

command -v zenity >/dev/null || { echo 'Error: zenity is not installed (sudo apt install zenity  or  sudo dnf install zenity).' >&2; exit 1; }
[[ -n ${DISPLAY-}${WAYLAND_DISPLAY-} ]] || { echo 'Error: no graphical display. Use main.sh instead.' >&2; exit 1; }
mkdir -p -- "$DB_ROOT" || exit 1
for module in validators formatters db_ops table_ops crud_ops; do
    source "$SCRIPT_DIR/lib/$module.sh" || exit 1
done

# ---------------- dialogs ----------------
z()      { zenity --title='Bash DBMS' "$@"; }
info()   { z --info --no-markup --width=360 --text="$1"; }
fail()   { z --error --no-markup --width=360 --text="$1"; }
ask() {   # trims outer spaces, like "read -r" does in the CLI
    local value
    value=$(z --entry --width=360 --text="$1") || return 1
    read -r value <<< "$value"
    printf '%s\n' "$value"
}
yes_no() { z --question --no-markup --width=360 --text="$1"; }
show()   { z --text-info --font='Monospace' --width=700 --height=450; }

pick() {   # <prompt> <items...>   prints the choice; status 1 on Cancel
    local text=$1 choice; shift
    choice=$(z --list --text="$text" --column='Choose' --hide-header --height=520 "$@") || return 1
    printf '%s\n' "${choice%%|*}"     # some zenity versions repeat it: a|a
}

# choose <prompt> <list_dbs|list_tables> <path>   picks from the CLI listing
choose() {
    local out choice
    local -a items
    out=$("$2" "$3" 2>&1) || { info "$out"; return 1; }
    mapfile -t items < <(sed -n 's/^  [0-9][0-9]*) //p' <<< "$out")
    choice=$(pick "$1" "${items[@]}") && [[ -n $choice ]] && printf '%s\n' "$choice"
}

# run <answers, one per line> <CLI function> <path>   shows its last message
run() {
    local out
    if out=$("$2" "$3" <<< "$1" 2>&1); then info "${out##*$'\n'}"; else fail "${out##*$'\n'}"; fi
}

# schema <db> <table>   fills the caller's names[] and types[], or shows why not
schema() {
    local err
    err=$(load_schema "$1" "$2" 2>&1) || { fail "$err"; return 1; }
    load_schema "$1" "$2"
}

# ---------------- database actions ----------------
gui_create_db() {
    local name
    name=$(ask 'Enter new database name:') || return
    run "$name" create_db "$DB_ROOT"
}

gui_drop_db() {
    local name
    name=$(choose 'Drop which database?' list_dbs "$DB_ROOT") || return
    yes_no "Permanently delete '$name'?" || return
    run "$name"$'\n'y drop_db "$DB_ROOT"
}

# connect_db checks the database, then calls db_menu. Here db_menu only
# records the path, so the GUI can open its own table menu.
db_menu() { ACTIVE_DB=$1; }

gui_connect_db() {
    local name
    name=$(choose 'Connect to which database?' list_dbs "$DB_ROOT") || return
    ACTIVE_DB=''
    connect_db "$DB_ROOT" <<< "$name" > /dev/null 2>&1
    if [[ -n $ACTIVE_DB ]]; then table_menu "$ACTIVE_DB"; else fail "Cannot connect to '$name'."; fi
}

# ---------------- table actions ----------------
gui_create_table() {
    local db=$1 table count col type answers i
    local -A seen=()
    table=$(ask 'Enter new table name:') || return
    is_valid_name "$table" || { fail 'Use only letters, digits and _ in the name.'; return; }
    [[ ! -e $db/$table && ! -L $db/$table && ! -e $db/.$table.meta && ! -L $db/.$table.meta ]] || { fail "Table '$table' already exists."; return; }
    count=$(ask 'Number of columns (1-99):') || return
    [[ $count =~ ^[1-9][0-9]?$ ]] || { fail 'Enter a number from 1 to 99.'; return; }

    answers=$table$'\n'$count
    for (( i = 1; i <= count; i++ )); do
        col=$(ask "Name of column $i (column 1 is the primary key):") || return
        # checked here so a retry never shifts the answers piped to create_table
        if ! is_valid_name "$col" || [[ -n ${seen[${col,,}]-} ]]; then
            fail 'Invalid or repeated column name.'
            (( i-- )); continue
        fi
        seen[${col,,}]=1
        type=$(pick "Type of column $col" int string) && is_valid_type "$type" || return
        answers+=$'\n'$col$'\n'$type
    done
    run "$answers" create_table "$db"
}

gui_drop_table() {
    local db=$1 table
    table=$(choose 'Drop which table?' list_tables "$db") || return
    yes_no "Permanently delete table '$table' and all its data?" || return
    run "$table"$'\n'y drop_table "$db"
}
gui_insert() {
    local db=$1 table value msg next i
    local -a names types values=()
    table=$(choose 'Insert into which table?' list_tables "$db") || return
    schema "$db" "$table" || return
    while true; do
        values=()
        i=0
        while (( i < ${#names[@]} )); do
            value=$(ask "${names[i]} (${types[i]}):") || return    # Cancel writes nothing
            if ! value_is_valid "${types[i]}" "$value"; then
                fail "$(_print_type_error "${types[i]}" "$value" 2>&1)"; continue
            fi
            if (( i == 0 )) && pk_exists "$db" "$table" "$value"; then
                fail "${names[0]} '$value' already exists."; continue
            fi
            values+=("$value")
            (( i++ ))
        done
        if msg=$(insert_row "$db" "$table" "${values[@]}" 2>&1); then
            next=$(pick "Row inserted into '$table'." 'Insert another row' 'Back to Table Menu') || return
        else
            fail "$msg"
            next=$(pick "Insert into: $table" 'Insert another row' 'Back to Table Menu') || return
        fi
        [[ $next == 'Insert another row' ]] || return
    done
}

gui_select() {
    local db=$1 table mode cols fcol_name fcol fval out i
    local -a names types
    table=$(choose 'Select from which table?' list_tables "$db") || return
    schema "$db" "$table" || return
    while true; do
        fcol=''
        mode=$(pick "Select from: $table" 'All rows' 'Select columns / filter' 'Back to Table Menu') || return
        case $mode in
            'All rows')
                if out=$(select_rows "$db" "$table" 2>&1); then
                    show <<< "$out"
                else
                    fail "$out"
                fi ;;
            'Select columns / filter')
                cols=$(ask "$(show_columns)"$'\n'"Column numbers (e.g. 1,3; blank = all):") || continue
                cols=${cols// /}
                fcol_name=$(pick 'Filter by which column?' 'No filter (all rows)' "${names[@]}") || continue
                if [[ $fcol_name != 'No filter (all rows)' ]]; then
                    for i in "${!names[@]}"; do
                        [[ ${names[i]} == "$fcol_name" ]] && fcol=$(( i + 1 ))
                    done
                    [[ -n $fcol ]] || { fail "Invalid column '$fcol_name'."; continue; }
                    fval=$(ask "$fcol_name (${types[fcol-1]}):") || continue
                    if out=$(select_rows "$db" "$table" "$cols" "$fcol" "$fval" 2>&1); then
                        show <<< "$out"
                    else
                        fail "$out"
                    fi
                else
                    if out=$(select_rows "$db" "$table" "$cols" 2>&1); then
                        show <<< "$out"
                    else
                        fail "$out"
                    fi
                fi ;;
            'Back to Table Menu') return ;;
            *) return ;;
        esac
    done
}

gui_delete() {
    local db=$1 table fcol_name fcol fval preview msg next i
    local -a names types
    table=$(choose 'Delete from which table?' list_tables "$db") || return
    schema "$db" "$table" || return
    while true; do
        fcol=''
        fcol_name=$(pick "Delete from '$table': filter by which column?" "${names[@]}" 'Back to Table Menu') || return
        [[ $fcol_name != 'Back to Table Menu' ]] || return
        for i in "${!names[@]}"; do
            [[ ${names[i]} == "$fcol_name" ]] && fcol=$(( i + 1 ))
        done
        [[ -n $fcol ]] || continue
        fval=$(ask "$fcol_name (${types[fcol-1]}):") || continue
        preview=$(select_rows "$db" "$table" "" "$fcol" "$fval" 2>&1) || {
            fail "$preview"
            continue
        }
        show <<< "$preview" || continue
        yes_no "Delete these matching row(s)?" || continue
        if msg=$(delete_row "$db" "$table" "$fcol" "$fval" 2>&1); then
            next=$(pick "Row(s) deleted from '$table'." 'Delete more rows' 'Back to Table Menu') || return
            [[ $next == 'Delete more rows' ]] || return
        else
            fail "$msg"
        fi
    done
}

gui_update() {
    local db=$1 table fcol_name fcol fval preview column col value msg next i
    local -a names types
    table=$(choose 'Update which table?' list_tables "$db") || return
    schema "$db" "$table" || return
    while true; do
        fcol=''
        col=''
        fcol_name=$(pick "Update '$table': filter by which column?" "${names[@]}" 'Back to Table Menu') || return
        [[ $fcol_name != 'Back to Table Menu' ]] || return
        for i in "${!names[@]}"; do
            [[ ${names[i]} == "$fcol_name" ]] && fcol=$(( i + 1 ))
        done
        [[ -n $fcol ]] || continue
        fval=$(ask "$fcol_name (${types[fcol-1]}):") || continue
        preview=$(select_rows "$db" "$table" "" "$fcol" "$fval" 2>&1) || {
            fail "$preview"
            continue
        }
        show <<< "$preview" || continue
        column=$(pick 'Update which column?' "${names[@]}" 'Back to Table Menu') || continue
        [[ $column != 'Back to Table Menu' ]] || return
        for i in "${!names[@]}"; do
            [[ ${names[i]} == "$column" ]] && col=$(( i + 1 ))
        done
        [[ -n $col ]] || continue
        value=$(ask "New $column (${types[col-1]}):") || continue
        if msg=$(update_value "$db" "$table" "$fcol" "$fval" "$col" "$value" 2>&1); then
            next=$(pick "Row(s) updated in '$table'." 'Update more rows' 'Back to Table Menu') || return
            [[ $next == 'Update more rows' ]] || return
        else
            fail "$msg"
        fi
    done
}

# ---------------- menus ----------------
table_menu() {   # <db path>
    local db=$1 choice
    while true; do
        if [[ ! -d $db || -L $db ]]; then
            fail "Database '${db##*/}' no longer exists."
            return 1
        fi
        choice=$(pick "Database: ${db##*/}" \
            'Create Table' 'List Tables' 'Drop Table' 'Insert into Table' \
            'Select From Table' 'Delete From Table' 'Update Row' \
            'Back to Main Menu' 'Exit') || return 0
        case $choice in
            'Create Table')      gui_create_table "$db" ;;
            'List Tables')       info "$(list_tables "$db" 2>&1)" ;;
            'Drop Table')        gui_drop_table "$db" ;;
            'Insert into Table') gui_insert "$db" ;;
            'Select From Table') gui_select "$db" ;;
            'Delete From Table') gui_delete "$db" ;;
            'Update Row')        gui_update "$db" ;;
            'Back to Main Menu') return 0 ;;
            'Exit')              exit 0 ;;
        esac
    done
}

main_gui() {
    local choice
    while true; do
        choice=$(pick 'Bash DBMS Main Menu' 'Create Database' 'List Databases' \
            'Connect to Database' 'Drop Database' 'Exit') || break
        case $choice in
            'Create Database')     gui_create_db ;;
            'List Databases')      info "$(list_dbs "$DB_ROOT" 2>&1)" ;;
            'Connect to Database') gui_connect_db ;;
            'Drop Database')       gui_drop_db ;;
            'Exit')                break ;;
        esac
    done
}

main_gui
