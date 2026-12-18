#!/bin/bash
#
# install_python.sh - stage the Python framework xLights embeds on macOS into
# python/ of the bundle:
#
#   python/Python.framework   BeeWare's Python-Apple-support macOS framework,
#                             universal (arm64 + x86_64). xLights copies it into
#                             the app, trimmed, and signs it.
#   python/include            its headers, outside the framework: clang treats
#                             anything under a .framework as a framework header
#                             and warns on every quoted #include in CPython's.
#   python/VERSIONS           BeeWare's list of what the framework contains.
#
# Downloaded, not built, like ispc. The release and its checksum are pinned in
# PYTHON_VERSION, shared with the Windows leg (install_python.ps1).

set -e

. ../env.sh

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
BASE_DEPS_DIR=$( dirname -- "${SCRIPT_DIR}" )
PIN="${BASE_DEPS_DIR}/PYTHON_VERSION"

VERSION=$(sed -n 's/^version=//p' "${PIN}")
TAG=$(sed -n 's/^apple_support=//p' "${PIN}")
SHA=$(sed -n 's/^apple_sha256=//p' "${PIN}")
MINOR=${TAG%-*}
if [ -z "${VERSION}" ] || [ -z "${TAG}" ] || [ -z "${SHA}" ] || [ "${MINOR}" == "${TAG}" ]; then
    echo "install_python: PYTHON_VERSION needs version=, apple_support=<minor>-b<build> and apple_sha256=" >&2
    exit 1
fi
case "${VERSION}" in
    "${MINOR}".*) ;;
    *)
        echo "install_python: apple_support ${TAG} is Python ${MINOR} but version is ${VERSION}" >&2
        exit 1
        ;;
esac

FILE="Python-${MINOR}-macOS-support.${TAG#*-}.tar.gz"
URL="https://github.com/beeware/Python-Apple-support/releases/download/${TAG}/${FILE}"
WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT

curl -L --fail --retry 3 --retry-delay 5 -o "${WORK}/${FILE}" "${URL}"
GOT=$(shasum -a 256 "${WORK}/${FILE}" | awk '{print $1}')
if [ "${GOT}" != "${SHA}" ]; then
    echo "install_python: ${FILE} has sha256 ${GOT}, PYTHON_VERSION expects ${SHA}" >&2
    exit 1
fi
tar -xzf "${WORK}/${FILE}" -C "${WORK}"

FW="${WORK}/Python.xcframework/macos-arm64_x86_64/Python.framework"
if [ ! -f "${FW}/Versions/${MINOR}/lib/python${MINOR}/os.py" ] || [ ! -f "${FW}/Versions/${MINOR}/include/python${MINOR}/Python.h" ]; then
    echo "install_python: ${FILE} has no macOS Python ${MINOR} framework" >&2
    exit 1
fi

DEST="${BASE_DEPS_DIR}/python"
rm -rf "${DEST}"
mkdir -p "${DEST}"
mv "${FW}" "${DEST}/Python.framework"
cp -R "${DEST}/Python.framework/Versions/${MINOR}/include/python${MINOR}" "${DEST}/include"
cp "${WORK}/VERSIONS" "${DEST}/VERSIONS"
echo "${TAG}" > "${DEST}/.python_apple_support"
echo "install_python: Python ${MINOR} (${TAG}) staged in ${DEST}"
