#!/bin/bash

PROJECT_LIST=""

if [ "${EBCRS20A1:-false}" == "true" ]; then
	PROJECT_LIST="$PROJECT_LIST EBCRS20"
	PROJECT="ebcrs20a1"

	export PROJECT_LIST
	export PROJECT
	./imx8_yocto6.0_rs20_officialbuild.sh
fi

if [ "${EBCRS20A2:-false}" == "true" ]; then
    PROJECT_LIST="$PROJECT_LIST EBCRS20A2"
    PROJECT="ebcrs20a2"
    export PROJECT_LIST PROJECT
    ./imx8_yocto6.0_rs20_officialbuild.sh
fi
