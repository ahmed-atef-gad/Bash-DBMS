#!/usr/bin/env bash
# Shared helpers: table existence, schema, exact PK lookup, table printer.
# Owner: Developer B

: "${DELIM:=|}"   # field delimiter in data files (team contract)

# table_exists <db_path> <table>
table_exists() {
    [[ $2 =~ ^[A-Za-z0-9_]+$ && -f $1/$2 && -f $1/.$2.meta ]]
}

# .meta layout: TABLE:name / COLS:n / then one name:type:[PK] line per column
meta_col_names() { awk -F: 'NR > 2 { print $1 }' "$1/.$2.meta"; }
meta_col_types() { awk -F: 'NR > 2 { print $2 }' "$1/.$2.meta"; }
pk_type()        { awk -F: 'NR == 3 { print $2; exit }' "$1/.$2.meta"; }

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
    [[ -n $3 ]] || return 1
    PK=$3 TYPE=$(pk_type "$1" "$2") awk -F "$DELIM" "$PK_AWK"'
        norm($1) == key { print; found = 1; exit }
        END { exit !found }' "$1/$2"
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
