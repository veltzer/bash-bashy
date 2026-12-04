source src/core/assert.sh
source src/core/log.sh
source src/core/latest.sh
source src/core/install.sh

# these tests must not touch the network: curl is replaced by a function that
# answers with a counter, so a test can tell a fetch from a cache hit. The fetch
# runs in a command substitution, so the counter lives in a file.

function _latest_test_setup() {
	BASHY_LATEST_CACHE=$(mktemp --directory)
	_latest_test_counter=$(mktemp)
	echo 0 > "${_latest_test_counter}"
	function curl() {
		local count
		count=$(( $(< "${_latest_test_counter}") + 1 ))
		echo "${count}" > "${_latest_test_counter}"
		[[ "${_latest_test_fail:-0}" -eq 1 ]] && return 22
		# a server that answers 200 with nothing
		[[ "${_latest_test_empty:-0}" -eq 1 ]] && return 0
		echo "answer ${count}"
	}
}

# _latest_test_fetches
# How many times curl was called since the setup.
function _latest_test_fetches() {
	cat "${_latest_test_counter}"
}

function _latest_test_teardown() {
	unset -f curl
	rm -rf "${BASHY_LATEST_CACHE}" "${_latest_test_counter}"
	unset _latest_test_fail _latest_test_empty
	bashy_install_args
}

function testLatestCachesWithinTtl() {
	_latest_test_setup
	bashy_install_args
	local out
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 1"
	# a second ask within the ttl is answered from the cache, without a fetch
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 1"
	_bashy_assert_equal "$(_latest_test_fetches || true)" "1"
	# the echoing form gives the same answer
	_bashy_assert_equal "$(bashy_fetch_latest "https://example.com/latest" || true)" "answer 1"
	# another url is another entry
	bashy_fetch_latest "https://example.com/other" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 2"
	_latest_test_teardown
	return 0
}

function testLatestExpiresAfterTtl() {
	_latest_test_setup
	bashy_install_args
	local out
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	# age the entry past the ttl
	local file
	_bashy_latest_file "https://example.com/latest" file
	touch --date="@$(( $(date +%s || true) - BASHY_LATEST_TTL - 1 ))" "${file}"
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 2"
	_latest_test_teardown
	return 0
}

function testLatestRefreshAndForceSkipCache() {
	_latest_test_setup
	local out
	bashy_install_args
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	bashy_install_args --refresh || _bashy_assert_fail
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 2"
	# --force implies --refresh
	bashy_install_args --force || _bashy_assert_fail
	_bashy_assert_equal "${BASHY_INSTALL_REFRESH}" "1"
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 3"
	# the refreshed answer is what a plain run gets next
	bashy_install_args
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 3"
	_bashy_assert_equal "$(_latest_test_fetches || true)" "3"
	_latest_test_teardown
	return 0
}

function testLatestFailureIsNotCached() {
	_latest_test_setup
	bashy_install_args
	local out
	_latest_test_fail=1
	bashy_fetch_latest "https://example.com/latest" out 2> /dev/null && _bashy_assert_fail
	_latest_test_fail=0
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 2"
	_latest_test_teardown
	return 0
}

function testLatestEmptyAnswerIsAnErrorAndNotCached() {
	_latest_test_setup
	bashy_install_args
	local out="untouched"
	_latest_test_empty=1
	bashy_fetch_latest "https://example.com/latest" out 2> /dev/null && _bashy_assert_fail
	_bashy_assert_equal "${out}" "untouched"
	_latest_test_empty=0
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 2"
	_latest_test_teardown
	return 0
}

function testLatestListAndClean() {
	_latest_test_setup
	bashy_install_args
	local out
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	[[ "$(bashy_latest_list || true)" == *"https://example.com/latest" ]] || _bashy_assert_fail
	bashy_latest_clean > /dev/null
	[[ -d "${BASHY_LATEST_CACHE}" ]] && _bashy_assert_fail
	_latest_test_teardown
	return 0
}

function testLatestForget() {
	_latest_test_setup
	bashy_install_args
	local out
	# nothing kept yet, so nothing to drop
	bashy_latest_forget "https://example.com/latest" && _bashy_assert_fail
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	bashy_latest_forget "https://example.com/latest" || _bashy_assert_fail
	_bashy_assert_equal "$(bashy_latest_list || true)" ""
	# the next ask goes to the network again
	bashy_fetch_latest "https://example.com/latest" out || _bashy_assert_fail
	_bashy_assert_equal "${out}" "answer 2"
	_latest_test_teardown
	return 0
}

# a release fetched before its assets were uploaded must not stay cached
function testLatestAssetMissForgetsRelease() {
	_latest_test_setup
	bashy_install_args
	local out
	bashy_github_release "owner/repo" out || _bashy_assert_fail
	local json='{"url": "https://api.github.com/repos/owner/repo/releases/123", "assets": [
		{"browser_download_url": "https://e.com/tool.exe"}
	]}'
	bashy_github_asset "${json}" "linux" > /dev/null 2>&1 && _bashy_assert_fail
	bashy_github_release "owner/repo" out || _bashy_assert_fail
	_bashy_assert_equal "$(_latest_test_fetches || true)" "2"
	# a match leaves the kept answer alone
	bashy_github_asset "${json}" "exe$" > /dev/null || _bashy_assert_fail
	bashy_github_release "owner/repo" out || _bashy_assert_fail
	_bashy_assert_equal "$(_latest_test_fetches || true)" "2"
	_latest_test_teardown
	return 0
}

function testLatestUpgradeStamp() {
	_latest_test_setup
	# a plugin bashy_upgrade never ran is not fresh
	bashy_upgrade_fresh "foo" && _bashy_assert_fail
	bashy_upgrade_mark "foo"
	bashy_upgrade_fresh "foo" || _bashy_assert_fail
	bashy_upgrade_fresh "bar" && _bashy_assert_fail
	# past the ttl it has to be checked again
	touch --date="@$(( $(date +%s || true) - BASHY_LATEST_TTL - 1 ))" "${BASHY_LATEST_CACHE}/upgrade/foo"
	bashy_upgrade_fresh "foo" && _bashy_assert_fail
	# the stamps are not cached answers, so the list does not show them
	bashy_upgrade_mark "foo"
	_bashy_assert_equal "$(bashy_latest_list || true)" ""
	# and cleaning the cache forgets them
	bashy_latest_clean > /dev/null
	bashy_upgrade_fresh "foo" && _bashy_assert_fail
	_latest_test_teardown
	return 0
}
