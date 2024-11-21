#!/bin/bash

# Clear the terminal upon starting script
clear

#----------------------------------------------------

# The sending/receiving pools
S_POOL="safepool_a"
R_POOL="safepool_b"

# The home directory, and the log name
HOME="/home/grand-citadel"
LOG_NAME="sync"

# Name and initials of server
SERVER_NAME="Grand-Citadel"
SERVER_INITIALS="GC"

# API key for PushBullet
PUSHBULLET_KEY="o.qazWOEjfs0ol01kudVvgAORQ73oL17Is"

# The time of day, in military time/24hr time, at which to perform sync (example: 0600 = 6AM; 1800 = 6PM)
SYNC_TIME=0600

# "Time check" sleep interval, in seconds
SLEEP_INTERVAL=30

# Successful sync sleep interval, in seconds (this is a safeguard to ensure the sync loop doesnt try to execute twice during the sync period, in the case that there is very little or nothing to sync between pools)
SUCCESS_SLEEP_INTERVAL=300

#----------------------------------------------------

# PushBullet notification sender preface
PUSHBULLET_PREFACE="-u ${PUSHBULLET_KEY}: -X POST https://api.pushbullet.com/v2/pushes -d type=note"

# Create the log directory, and log file, if one or both doesnt already exist
mkdir -p "${HOME}/logs/"
touch "${HOME}/logs/${LOG_NAME}.log"

# Direct path to the log file
LOG="${HOME}/logs/${LOG_NAME}.log"

#----------------------------------------------------

# Function to handle pool synchronization
sync_pools() {

    echo "Beginning \"${S_POOL}-${R_POOL}\" sync at $(date +%Y-%m-%d_%H-%M)." | tee -a "${LOG}"

    # Check for snapshot count
    snapshot_count=$(zfs list -t snapshot -r "${S_POOL}" -o name | grep "^${S_POOL}@" | wc -l)

    # Simple check to notify the log that more than 1 snapshot found
    if [ "${snapshot_count}" -gt 1 ]; then
        echo "Found more than 1 snapshot on \"${S_POOL}\", pruning..." | tee -a "${LOG}"
    fi

    # If more than 1 snapshot found, prune the youngest snapshots
    while [ "${snapshot_count}" -gt 1 ]; do

        # Find the youngest snapshot
        youngest_snapshot=$(zfs list -t snapshot -r "${S_POOL}"  -o name | grep "^${S_POOL}@" | tail -n 1)

        echo "Found youngest snapshot \"${youngest_snapshot}\" on \"${S_POOL}\"; pruning..." | tee -a "${LOG}"

        # Attempt to destroy the youngest snapshot
        if zfs destroy -r "${youngest_snapshot}"; then

            echo "Successfully destroyed snapshot: ${youngest_snapshot}." | tee -a "${LOG}"

            # Update snapshot_count after successfully destroying a snapshot
            snapshot_count=$(zfs list -t snapshot -r "${S_POOL}" -o name | grep "^${S_POOL}@" | wc -l)

        # If function cannot prune excess snapshots
        else

            sync_failure "Too many snapshots on \"${S_POOL}\"; failed to destroy snapshot ${youngest_snapshot}!"

        fi

    done
    
    # If snapshot count is equivalent to 0, perform full sync
    if [ "${snapshot_count}" -eq 0 ]; then

        echo "No snapshots exist on \"${S_POOL}\", was this an error? Commencing full sync..." | tee -a "${LOG}"

        # Create new snapshot for S_POOL, with the name being the current date and time, and save this name in a variable
        new_snapshot="${S_POOL}@$(date +%Y-%m-%d_%H-%M)"
        echo "Creating snapshot \"${new_snapshot}\"."  | tee -a "${LOG}"
        zfs snapshot -r "${new_snapshot}"

        # Perform full sync between S_POOL and R_POOL
        if zfs send -R "${new_snapshot}" | zfs receive -F "${R_POOL}"; then

            sync_success "Completed \"${S_POOL}-${R_POOL}\" full sync at $(date +%Y-%m-%d_%H-%M)!"

        # If sync fails during full sync send/receive attempt
        else

            sync_failure "Failed \"${S_POOL}-${R_POOL}\" full sync at $(date +%Y-%m-%d_%H-%M)!"

        fi
    
    # If snapshot count is equal to 1, begin incremental sync
    elif [ "${snapshot_count}" -eq 1 ]; then

        echo "Beginning sync operation..." | tee -a "${LOG}"

        # Create new snapshot for S_POOL, with the name being the current date and time, and save this name in a variable
        new_snapshot="${S_POOL}@$(date +%Y-%m-%d_%H-%M)"
        echo "Creating snapshot \"${new_snapshot}\"."  | tee -a "${LOG}"
        zfs snapshot -r "${new_snapshot}"

        # Find the oldest snapshot of S_POOL
        oldest_snapshot=$(zfs list -t snapshot -r "${S_POOL}" -o name | grep "^${S_POOL}@" | head -n 1)

        # Perform incremental sync between S_POOL and R_POOL
        if zfs send -R -i "${oldest_snapshot}" "${new_snapshot}" | zfs receive -F "${R_POOL}"; then

            # Check for snapshot count
            snapshot_count=$(zfs list -t snapshot -r "${S_POOL}" -o name | grep "^${S_POOL}@" | wc -l)

            # If snapshot count is greater than 1 (it must be, but this check is for all intensive purposes)
            if [ "${snapshot_count}" -gt 1 ]; then

                # Find the oldest snapshot of S_POOL
                oldest_snapshot=$(zfs list -t snapshot -r "${S_POOL}" -o name | grep "^${S_POOL}@" | head -n 1)

                echo "Removing oldest snapshot: ${oldest_snapshot}" | tee -a "${LOG}"

                # ZFS destroy the oldest snapshot
                zfs destroy -r "${oldest_snapshot}"

            # If snapshot count is equal to or lesser than 1 (likely impossible scenario)
            else

                echo "Less than 2 snapshots exist, no destroy this time. Is this an error?" | tee -a "${LOG}"

            fi

            sync_success "Completed \"${S_POOL}-${R_POOL}\" incremental sync at $(date +%Y-%m-%d_%H-%M)!"

        # If sync fails during send/receive attempt
        else

            sync_failure "Failed \"${S_POOL}-${R_POOL}\" incremental sync at $(date +%Y-%m-%d_%H-%M)!"

        fi

    fi

}

# Any successes get sent here, with some type of message args
sync_success() {

    echo "Sync Successful: ${1}" | tee -a "${LOG}"
    curl ${PUSHBULLET_PREFACE} -d title="${SERVER_INITIALS} Sync Success!" -d body="${SERVER_NAME}: ${1}" > /dev/null 2>&1
    
    # Sleep for extra time upon sync success, to make sure sync does not run twice during sync period
    sleep ${SUCCESS_SLEEP_INTERVAL}

    main_loop

}

# Any failures get sent here, with some type of message args
sync_failure() {

    echo "Sync failure: ${1}" | tee -a "${LOG}"
    curl ${PUSHBULLET_PREFACE} -d title="${SERVER_INITIALS} Sync Failure!" -d body="${SERVER_NAME}: ${1}" > /dev/null 2>&1
    
    # Wait for user intervention
    read -p "Press Enter when ready to retry..." dummyvar
    
    # Retry sync
    sync_pools
}

# Main loop
main_loop() {

    # Inform the user and the log that the script is starting
    printf "Starting sync script at $(date +%Y-%m-%d_%H-%M):\nSyncing \"${S_POOL}-${R_POOL}\" at time ${SYNC_TIME}, checking every ${SLEEP_INTERVAL} seconds.\n" | tee -a "${LOG}"

    # Small script to check the time, check if it is 6:00AM, and to either sync the pools if it is, or wait some time to check again
    while true; do

        if [[ $(date +%H%M) == ${SYNC_TIME} ]]; then
            sync_pools
        fi

        sleep ${SLEEP_INTERVAL}

    done

}

main_loop