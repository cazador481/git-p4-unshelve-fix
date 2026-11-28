#!/bin/sh

test_description='git p4 sync of many changelists and labels

Sync fetches the descriptions and the file contents of several changelists
with one p4 command; check that the result does not depend on where the
batches end, on running p4 queries concurrently, and that labels are
resolved to the right commits.'

GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME=main
export GIT_TEST_DEFAULT_INITIAL_BRANCH_NAME

. ./lib-git-p4.sh

test_expect_success 'start p4d' '
	start_p4d
'

# submit_changes FIRST LAST: one changelist per number, each editing main/f
# to "edit N". Some of them also add, delete, rename or chmod other files.
# sync fetches the changelists in batches of 32 to start with: 6..75 are
# split after 37, and 76..115 after 107.
submit_changes () {
	i=$1
	while test $i -le $2
	do
		if test $i = 1
		then
			mkdir -p main &&
			echo "edit $i" >main/f &&
			p4 add main/f
		else
			p4 edit main/f &&
			echo "edit $i" >main/f
		fi &&
		case $i in
		5)
			echo del >main/del &&
			p4 add main/del
			;;
		20)
			p4 delete main/del
			;;
		25)
			echo "#!/bin/sh" >main/x.sh &&
			p4 add main/x.sh
			;;
		30)
			p4 edit main/x.sh &&
			p4 reopen -t text+x main/x.sh
			;;
		35)
			echo old >main/old &&
			p4 add main/old
			;;
		40)
			p4 edit main/old &&
			p4 move main/old main/new
			;;
		50 | 60 | 70 | 80 | 90 | 100)
			echo "added $i" >main/n$i &&
			p4 add main/n$i
			;;
		37 | 38 | 107 | 108)
			# the last and first changelist of two batches of sync
			echo "edge $i" >main/edge$i &&
			p4 add main/edge$i
			;;
		esac &&
		p4 submit -d "change $i" ||
		return 1
		i=$((i + 1))
	done
}

# The commit of the changelist N, in the current git repository
commit_for () {
	git log -1 --format=%H --grep="change = $1]" p4/master
}

# Check the p4/master of the current git repository after the import of
# changelists 1..TOTAL (TOTAL >= 40): one commit per changelist, in order,
# with the content and the mode that each of them has in the depot.
verify_import () {
	total=$1 &&
	(cd "$cli" && p4 changes -r) >p4changes &&
	sed "s/^Change \([0-9]*\) .*/\1/" p4changes >"$TRASH_DIRECTORY/changes" &&
	git log --reverse --format=%B p4/master >messages &&
	sed -n "s/^\[git-p4: .*change = \([0-9]*\)\]$/\1/p" messages >trailers &&
	test_line_count = $total trailers &&
	test_cmp "$TRASH_DIRECTORY/changes" trailers &&
	git rev-list --count p4/master >count &&
	echo $total >expect &&
	test_cmp expect count &&

	for n in 1 2 31 32 33 34 36 37 38 39 63 64 65 106 107 108 109 $total
	do
		test $n -le $total || continue
		echo "edit $n" >expect &&
		git show "p4/master~$((total - n)):main/f" >actual &&
		test_cmp expect actual || return 1
	done &&

	git ls-tree "p4/master~$((total - 29))" main/x.sh >actual &&
	test_grep "^100644 " actual &&
	git ls-tree "p4/master~$((total - 30))" main/x.sh >actual &&
	test_grep "^100755 " actual &&

	git cat-file -e "p4/master~$((total - 19)):main/del" &&
	test_must_fail git cat-file -e "p4/master~$((total - 20)):main/del" &&

	git cat-file -e "p4/master~$((total - 39)):main/old" &&
	test_must_fail git cat-file -e "p4/master~$((total - 39)):main/new" &&
	test_must_fail git cat-file -e "p4/master~$((total - 40)):main/old" &&
	echo old >expect &&
	git show "p4/master~$((total - 40)):main/new" >actual &&
	test_cmp expect actual &&

	for n in 37 107
	do
		test $n -le $total || continue
		echo "edge $n" >expect &&
		git show "p4/master~$((total - n)):main/edge$n" >actual &&
		test_cmp expect actual &&
		test_must_fail git cat-file -e "p4/master~$((total - n)):main/edge$((n + 1))" &&
		echo "edge $((n + 1))" >expect &&
		git show "p4/master~$((total - n - 1)):main/edge$((n + 1))" >actual &&
		test_cmp expect actual || return 1
	done &&

	echo "added 50" >expect &&
	git show "p4/master~$((total - 50)):main/n50" >actual &&
	test_cmp expect actual &&
	test_must_fail git cat-file -e "p4/master~$((total - 49)):main/n60"
}

test_expect_success 'sync imports many changelists, then more on top' '
	test_when_finished cleanup_git &&
	(
		cd "$cli" &&
		submit_changes 1 5
	) &&
	git p4 clone --dest="$git" //depot@all &&
	(
		cd "$cli" &&
		submit_changes 6 75
	) &&
	(
		cd "$git" &&
		git p4 sync &&
		verify_import 75
	) &&
	(
		cd "$cli" &&
		submit_changes 76 115
	) &&
	(
		cd "$git" &&
		git p4 sync &&
		verify_import 115
	) &&
	(
		cd "$git" &&
		git p4 sync >out &&
		test_grep "No changes to import" out &&
		verify_import 115
	)
'

test_expect_success 'labels are mapped to the commits of their changelists' '
	test_when_finished cleanup_git &&
	git p4 clone --dest="$git" //depot/main@all &&
	(
		cd "$cli" &&
		submit_changes 116 118 &&
		p4 changes -r >p4changes &&
		sed "s/^Change \([0-9]*\) .*/\1/" p4changes >"$TRASH_DIRECTORY/allchanges"
	) &&
	# the number of the Nth changelist of the depot
	nth_change () {
		sed -n "$1p" "$TRASH_DIRECTORY/allchanges"
	} &&
	(
		cd "$cli" &&
		p4 tag -l L_OLD1 "//depot/...@$(nth_change 10)" &&
		p4 tag -l L_OLD2 "//depot/...@$(nth_change 50)" &&
		p4 tag -l L_SAME "//depot/...@$(nth_change 50)" &&
		p4 tag -l L_OLD3 "//depot/...@$(nth_change 90)" &&
		p4 tag -l L_DUP "//depot/...@$(nth_change 70)" &&
		p4 tag -l L_SPLIT "//depot/...@$(nth_change 80)" &&
		p4 tag -l L_NEW1 "//depot/...@$(nth_change 116)" &&
		p4 tag -l L_LATER "//depot/...@$(nth_change 118)"
	) &&
	(
		cd "$git" &&

		# a second commit that claims changelist 70, and is younger
		# than the commit that imported it
		commit_for $(nth_change 70) >orig70 &&
		orig70=$(cat orig70) &&
		git log -1 --format=%B $orig70 >msg70 &&
		GIT_COMMITTER_DATE="1893456000 +0000" \
			git commit-tree -p "$orig70^" -F msg70 "$orig70^{tree}" >dup70 &&
		git branch other-branch70 $(cat dup70) &&

		# a second commit for changelist 80, younger as well, in which
		# "[git-p4:" and "change = N]" are on different lines, which
		# the regular expression of git rev-list :/ does not mind
		commit_for $(nth_change 80) >orig80 &&
		orig80=$(cat orig80) &&
		cat >msg80 <<-EOF &&
		A commit that mentions
		[git-p4: depot-paths = "//depot/main/":
		options = none:
		change = $(nth_change 80)]
		EOF
		GIT_COMMITTER_DATE="1893456000 +0000" \
			git commit-tree -p "$orig80^" -F msg80 "$orig80^{tree}" >dup80 &&
		git branch other-branch80 $(cat dup80) &&

		# only the first two new changelists are imported; L_NEW1 is
		# resolved with the commit being written, L_LATER cannot be
		git p4 sync --import-labels --max-changes 2 &&

		git tag >tags &&
		cat >expect <<-\EOF &&
		L_DUP
		L_NEW1
		L_OLD1
		L_OLD2
		L_OLD3
		L_SAME
		L_SPLIT
		EOF
		test_cmp expect tags &&

		commit_for $(nth_change 10) >expect &&
		git rev-parse L_OLD1^{commit} >actual &&
		test_cmp expect actual &&
		commit_for $(nth_change 50) >expect &&
		git rev-parse L_OLD2^{commit} >actual &&
		test_cmp expect actual &&
		git rev-parse L_SAME^{commit} >actual &&
		test_cmp expect actual &&
		commit_for $(nth_change 90) >expect &&
		git rev-parse L_OLD3^{commit} >actual &&
		test_cmp expect actual &&
		commit_for $(nth_change 116) >expect &&
		git rev-parse L_NEW1^{commit} >actual &&
		test_cmp expect actual &&

		# two commits claim changelists 70 and 80: the youngest one
		# wins, as with git rev-list :/
		git rev-list --max-count=1 ":/\[git-p4:.*change = $(nth_change 70)\]" >expect &&
		test_cmp dup70 expect &&
		git rev-parse L_DUP^{commit} >actual &&
		test_cmp dup70 actual &&
		test_cmp_rev ! L_DUP^{commit} $orig70 &&
		git rev-list --max-count=1 ":/\[git-p4:.*change = $(nth_change 80)\]" >expect &&
		test_cmp dup80 expect &&
		git rev-parse L_SPLIT^{commit} >actual &&
		test_cmp dup80 actual &&
		test_cmp_rev ! L_SPLIT^{commit} $orig80 &&

		# not imported, so no commit: never to be tried again
		test_might_fail git config --get-all git-p4.ignoredP4Labels >ignored &&
		echo L_LATER >expect &&
		test_cmp expect ignored
	)
'

test_expect_success 'concurrent p4 queries do not change the result' '
	git2="$TRASH_DIRECTORY/git2" &&
	test_when_finished "rm -rf \"$git2\" && cleanup_git" &&
	git -c git-p4.importLabels=true p4 clone --dest="$git" //depot/main@all &&
	git -c git-p4.importLabels=true -c git-p4.parallelQueries=1 \
		p4 clone --dest="$git2" //depot/main@all &&
	(
		cd "$git" &&
		git rev-parse p4/master >../master-default &&
		git for-each-ref --format="%(refname) %(objectname)" refs/tags >../tags-default &&
		test_might_fail git config --get-all git-p4.ignoredP4Labels >../ignored-default
	) &&
	(
		cd "$git2" &&
		git rev-parse p4/master >../master-serial &&
		git for-each-ref --format="%(refname) %(objectname)" refs/tags >../tags-serial &&
		test_might_fail git config --get-all git-p4.ignoredP4Labels >../ignored-serial
	) &&
	test_line_count = 8 tags-default &&
	test_cmp master-default master-serial &&
	test_cmp tags-default tags-serial &&
	test_cmp ignored-default ignored-serial
'

test_done
