#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || $1 != /* ]]; then
    printf 'Usage: %s /absolute/backup-directory\n' "${0##*/}" >&2
    exit 2
fi

max_age_hours=${BACKUP_MAX_AGE_HOURS:-26}
if [[ ! "$max_age_hours" =~ ^[1-9][0-9]{0,2}$ ]]; then
    printf 'BACKUP_MAX_AGE_HOURS must be between 1 and 999.\n' >&2
    exit 2
fi

directory=$1
stamp_pattern='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z'
half_suffix_pattern='[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9]'
archive_pattern="cookiecraft-$stamp_pattern.$half_suffix_pattern$half_suffix_pattern.dump"
# Age starts at the archive's modification time. Temporary and empty files do not count.
if [[ -d "$directory" && ! -L "$directory" ]]; then
    recent=$(LC_ALL=C find "$directory" -maxdepth 1 -type f -perm 600 -size +0c \
        -name "$archive_pattern" -mmin "-$((max_age_hours * 60))" -print -quit)
    if [[ -n "$recent" ]]; then
        printf 'A recent PostgreSQL backup is present.\n'
        exit 0
    fi
fi

printf 'No recent PostgreSQL backup was found.\n' >&2
exit 1
