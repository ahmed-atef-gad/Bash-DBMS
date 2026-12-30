#!/usr/bin/env bash

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || {
    printf 'Error: Could not determine script directory.\n' >&2
    exit 1
}
readonly SCRIPT_DIR="$script_dir"
unset script_dir

readonly DB_ROOT="${SCRIPT_DIR}/databases"

if ! mkdir -p -- "$DB_ROOT"; then
    printf 'Error: Could not create databases directory: %s\n' "$DB_ROOT" >&2
    exit 1
fi

readonly -a MODULES=(
    "${SCRIPT_DIR}/lib/validators.sh"  
    "${SCRIPT_DIR}/lib/formatters.sh"   
    "${SCRIPT_DIR}/lib/db_ops.sh"       
    "${SCRIPT_DIR}/lib/table_ops.sh"    
    "${SCRIPT_DIR}/lib/crud_ops.sh"    
    "${SCRIPT_DIR}/lib/db_menu.sh"      
)

for module in "${MODULES[@]}"; do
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

main_menu() {
    local choice

    while true; do
        printf '\n========================\n'
        printf '   Bash DBMS Main Menu  \n'
        printf '========================\n'
        printf '1) Create Database\n'
        printf '2) List Databases\n'
        printf '3) Connect to Database\n'
        printf '4) Drop Database\n'
        printf '5) Exit\n'
        printf '========================\n'

        read -r -p 'Choose an option [1-5]: ' choice || {
            printf '\nExiting Bash DBMS. Goodbye!\n'
            break
        }

        case "$choice" in
            1) create_db "$DB_ROOT" ;;
            2) list_dbs "$DB_ROOT" ;;
            3) connect_db "$DB_ROOT" ;;
            4) drop_db "$DB_ROOT" ;;
            5)
                printf 'Goodbye!\n'
                break
                ;;
            *)
                printf 'Invalid option "%s". Please enter a number from 1 to 5.\n' "$choice" >&2
                ;;
        esac
    done
}

main_menu