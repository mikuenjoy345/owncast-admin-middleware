#!/bin/bash

ccommand=$1
user=$2
pass=$3
host=$4

usage () {
	printf "curl-oam.bash
Usage:
	show       <user> <pass> <host>                      | Shows the stream keys
	append     <user> <pass> <host> <key> <comment>      | Append a single stream key
	append-key <user> <pass> <host> <comment>            | Append an auto-generated stream key (don't pipe to jq(1))
	delete     <user> <pass> <host> <key>                | Delete a single key

Note:
  <host> must point at a owncast-admin-middle server.
  <user> and <pass> will be in your history; probably not good.
";
}

apppendd () {
	key="$1"
	comment="$2"
	echo "[{\"$key\":\"$comment\"}]" | curl --json @- -u "$user":"$pass" --basic "${host}/oam/api/streamkeys/append"
}

apppendd-key () {
	key=$(tr -dc '[:alnum:]' </dev/urandom | head -c 32)
	echo $key
	comment="$1"
	echo "[{\"$key\":\"$comment\"}]" | curl --json @- -u "$user":"$pass" --basic "${host}/oam/api/streamkeys/append"
}

delette () {
	key="$1"
	echo "[\"$key\"]" | curl --json @- -u "$user":"$pass" --basic "${host}/oam/api/streamkeys/delete"
}

showw () {
	curl -u "$user":"$pass" --basic "${host}/oam/api/streamkeys"
}

case $ccommand in
	append-key)
		apppendd-key $5
		;;
	append)
		apppendd $5 $6
		;;
	delete)
		delette $5
		;;
	show)
		showw 
		;;
	*)
		usage;;
esac

