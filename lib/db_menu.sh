#!/usr/bin/env bash
# Connected-database menu. Owner: Developer B
# db_ops.sh calls:  db_menu "$db_path"
# Returns 0 on "Back to Main Menu", 1 if the database is missing.

db_menu() {
    local db=${1%/} choice
    if [[ -z $db || ! -d $db ]]; then
        echo "Error: no database connected." >&2
        return 1
    fi
    while true; do
        if [[ ! -d $db ]]; then 
            { echo "Error: database no longer exists." >&2; return 1; }
        fi
        printf '\n=== Database: %s ===\n' "${db##*/}"
        printf '%s\n' "1) Create Table" "2) List Tables" "3) Drop Table" \
            "4) Insert into Table" "5) Select From Table" "6) Delete From Table" \
            "7) Update Row" "8) Back to Main Menu" "9) Exit"
        read -r -p "Choice: " choice || { echo; exit 0; }
        case $choice in
            1) create_table "$db" ;;
            2) list_tables "$db" ;;
            3) drop_table "$db" ;;
            4) insert_into_table "$db" ;;
            5) select_from_table "$db" ;;
            6) delete_from_table "$db" ;;
            7) update_row "$db" ;;
            8) return 0 ;;
            9) exit 0 ;;
            *) echo "Invalid choice. Enter 1-9." >&2 ;;
        esac
    done
}

