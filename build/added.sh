# shellcheck shell=bash
# What the build's installs add to /var, /etc/passwd and /etc/group, against the base's as added_record found them.
# bootc copies the image's /var into a deployment on install only, and an upgraded deployment's /etc keeps its own
# passwd and group: tmpfiles.d and sysusers.d make what the build added there too. The base's own are left as they
# are. Each function takes the root (/ in a build) and the record's directory. Sourced by build.sh.

# <root>: "<path> <type>" for everything in /var, NUL-terminated, sorted.
var_entries() {
    (cd "$1/" && find var -xdev -printf '/%p %y\0') | LC_ALL=C sort -z
}

# <root> <dir>: the base's, before the build's first change.
added_record() {
    mkdir -p "$2"
    var_entries "$1" > "$2/var"
    cp -- "$1/etc/passwd" "$1/etc/group" "$2/"
}

# <root> <dir>: sysusers.d lines for the users and groups the build added that none has yet, with their ids, and
# the members of those groups. A user whose fields a line cannot hold as they are is named instead.
added_users() {
    local -
    set +x
    local conf="$1/usr/lib/sysusers.d/psboot-users.conf" f t n
    mkdir -p "${conf%/*}"
    {
        # Never empty, so that awk counts it.
        echo '#'
        for f in "$1"/usr/lib/sysusers.d/*.conf "$1"/etc/sysusers.d/*.conf; do
            [ -f "$f" ] || continue
            while read -r t n _; do
                case "$t" in u | u! | g) echo "$t:$n" ;; esac
            done < "$f"
        done
    } > "$2/sysusers"
    awk -F: -v skipped="$2/users-skipped" '
        FNR == 1 { f++ }
        f == 1 { if ($1 != "g") hasuser[$2]; hasgroup[$2]; next }
        f == 2 { olduser[$1]; next }
        f == 3 { oldgroup[$1]; next }
        f == 4 { if (!($1 in olduser) && !($1 in hasuser)) user[++nu] = $0; next }
        !($1 in oldgroup) && !($1 in hasgroup) {
            printf "g %s %s\n", $1, $3
            n = split($4, m, ",")
            for (i = 1; i <= n; i++) members = members sprintf("m %s %s\n", m[i], $1)
        }
        END {
            for (i = 1; i <= nu; i++) {
                split(user[i], u, ":")
                # sysusers.d unquotes, unescapes and expands %; a home or shell is one word.
                if (u[5] ~ /["\\%]/ || u[6] !~ /^\/[^[:space:]"\\%]*$/ || u[7] !~ /^\/[^[:space:]"\\%]*$/) {
                    print user[i] > skipped
                    continue
                }
                printf "u %s %s:%s %s %s %s\n", u[1], u[3], u[4], u[5] == "" ? "-" : "\"" u[5] "\"", u[6], u[7]
            }
            printf "%s", members
        }' "$2/sysusers" "$2/passwd" "$2/group" "$1/etc/passwd" "$1/etc/group" > "$conf"
    if [ -s "$conf" ]; then
        echo "${conf#"$1"}, for the users and groups the build added:"
        cat "$conf"
    else
        rm "$conf"
    fi
    if [ -s "$2/users-skipped" ]; then
        echo "users the build added that no sysusers.d line makes:"
        cat "$2/users-skipped"
    fi
}

# <path>: as a tmpfiles.d field, in TMPFILES_FIELD; C-style escapes for all but plain characters.
tmpfiles_field() {
    local LC_ALL=C c i
    TMPFILES_FIELD=
    for ((i = 0; i < ${#1}; i++)); do
        c=${1:i:1}
        if [[ $c == [A-Za-z0-9/._+:@,=~-] ]]; then TMPFILES_FIELD+=$c; else TMPFILES_FIELD+=$(printf '\\x%02x' "'$c"); fi
    done
}

# <root> <path>: the path with its directory's symlinks resolved inside the root, in RESOLVED: bootc lint matches
# a line for /root/.ssh with /var/roothome/.ssh.
resolve_dir() {
    local rest=${2%/*} cur='' c t n=0
    rest=${rest#/}
    while [ -n "$rest" ]; do
        c=${rest%%/*}
        if [ "$c" = "$rest" ]; then rest=; else rest=${rest#*/}; fi
        case "$c" in
            '' | .) ;;
            ..) cur=${cur%/*} ;;
            *)
                if [ -L "$1$cur/$c" ] && [ $((n += 1)) -le 40 ]; then
                    t=$(readlink "$1$cur/$c")
                    case "$t" in /*) cur= ;; esac
                    rest=${t#/}${rest:+/$rest}
                else
                    cur+=/$c
                fi
                ;;
        esac
    done
    RESOLVED=$cur/${2##*/}
}

# <tree> <reason>: added_var's tree gets no lines.
why() {
    [[ ${bad[$1]:-} == *" $2"* ]] || bad[$1]+=", $2"
}

# <root> <dir>: tmpfiles.d lines for the directories and symlinks the build added to /var that no line has yet,
# as they are, in psboot-var.conf. Logs, caches and temporary files the build wrote go. Any other file stays and is
# named, and so is the tree the build added that holds it, which gets no lines: it is data, and its directories
# made empty in an upgraded deployment could look like broken data there. So is a tree with an owner no sysusers.d
# line makes, which systemd-tmpfiles fails on where an upgraded /etc lacks it.
added_var() {
    local -
    set +x
    local root=$1 conf="$1/usr/lib/tmpfiles.d/psboot-var.conf" e p t f line top mode user group
    local -a paths=() left=()
    local -A type=() bad=() listed=() users=([root]=1) groups=([root]=1) dir=()
    mkdir -p "${conf%/*}"
    while IFS= read -r -d '' e; do
        p=${e% *} t=${e##* }
        case "$p" in
            /var/tmp/*) rm -rf -- "${root:?}$p"; continue ;;
            /var/log/* | /var/cache/* | */share/applications/mimeinfo.cache)
                if [ "$t" != d ]; then rm -f -- "$root$p"; continue; fi ;;
        esac
        [ -e "$root$p" ] || [ -L "$root$p" ] || continue
        paths+=("$p")
        type[$p]=$t
    done < <(var_entries "$root" | LC_ALL=C comm -z -13 "$2/var" -)

    for f in "$root"/usr/lib/tmpfiles.d/*.conf "$root"/etc/tmpfiles.d/*.conf; do
        [ -f "$f" ] || continue
        while read -r line; do
            case "$line" in '' | '#'*) continue ;; esac
            line=${line#*[[:space:]]}
            line=${line#"${line%%[![:space:]]*}"}
            if [ "${line::1}" = '"' ]; then p=${line:1} p=${p%%\"*}; else p=${line%%[[:space:]]*}; fi
            printf -v p '%b' "$p"
            resolve_dir "$root" "$p"
            listed[$RESOLVED]=1
        done < "$f"
    done
    for f in "$root"/usr/lib/sysusers.d/*.conf "$root"/etc/sysusers.d/*.conf; do
        [ -f "$f" ] || continue
        while read -r t p _; do
            case "$t" in u | u!) users[$p]=1 groups[$p]=1 ;; g) groups[$p]=1 ;; esac
        done < "$f"
    done

    # Each path's tree: its topmost directory the build added.
    for p in "${paths[@]}"; do
        top=$p
        while [ -n "${type[${top%/*}]:-}" ]; do top=${top%/*}; done
        case "${type[$p]}" in
            d | l) ;;
            *)
                left+=("$p")
                [ "$top" = "$p" ] || why "$top" 'a file'
                ;;
        esac
        case "$p" in *%*) why "$top" 'a % in a path' ;; esac
        if [ "${type[$p]}" = d ] && [ -z "${listed[$p]:-}" ]; then
            read -r mode user group < <(stat -c '%a %U %G' "$root$p")
            dir[$p]=$(printf '%04d %s %s' "$mode" "$user" "$group")
            if [ -z "${users[$user]:-}" ] || [ -z "${groups[$group]:-}" ]; then why "$top" "owner $user:$group"; fi
        fi
    done

    for p in "${paths[@]}"; do
        [ -z "${listed[$p]:-}" ] || continue
        top=$p
        while [ -n "${type[${top%/*}]:-}" ]; do top=${top%/*}; done
        [ -z "${bad[$top]:-}" ] || continue
        tmpfiles_field "$p"
        case "${type[$p]}" in
            d) echo "d $TMPFILES_FIELD ${dir[$p]} - -" ;;
            l)
                line="L $TMPFILES_FIELD - - - - "
                tmpfiles_field "$(readlink "$root$p")"
                echo "$line$TMPFILES_FIELD"
                ;;
        esac
    done > "$conf"

    if [ -s "$conf" ]; then
        echo "${conf#"$root"}, for what the build added to /var:"
        cat "$conf"
    else
        rm "$conf"
    fi
    for top in "${!bad[@]}"; do
        echo "no tmpfiles.d lines for $top, which the build added:${bad[$top]#,}"
    done | LC_ALL=C sort
    if [ ${#left[@]} -gt 0 ]; then
        echo "files the build left in /var:"
        printf '  %s\n' "${left[@]}"
    fi
}
