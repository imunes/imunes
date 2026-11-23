proc getPrettyUsage { options } {
	lappend options {"help"	"Print this message"}

	set tabsize 4
	set tab_char "[string repeat " " $tabsize]"

	set usage    "Usage:\n"
	append usage "${tab_char}imunes \[OPTION...\] \[.imn FILE\]\n"
	append usage "\n"
	append usage "Options:\n"

	set no_secrets {}
	foreach opt $options {
		set vals [split [lindex $opt 0] "."]
		if { [lindex $vals end] == "secret" } {
			continue
		}

		set arg [lindex $vals 0]
		if { [lindex $vals 1] == "arg" } {
			lappend no_secrets [string length "-$arg.arg"]
		} else {
			lappend no_secrets [string length "-$arg"]
		}
	}

	set maxlen [tcl::mathfunc::max {*}$no_secrets]
	incr maxlen [expr $tabsize - ($maxlen % $tabsize)]

	foreach opt $options {
		set vals [split [lindex $opt 0] "."]
		if { [lindex $vals end] == "secret" } {
			continue
		}

		set arg [lindex $vals 0]
		if { [lindex $vals 1] == "arg" } {
			set arg "$arg.arg"
			set default_str " (default: '[lindex $opt end-1]')"
		} else {
			set default_str ""
		}

		append usage "${tab_char}-$arg"
		append usage "[string repeat " " [expr $maxlen - [string length $arg]]]"
		append usage "[lindex $opt end]${default_str}\n"
	}

	append usage "\nExamples:\n"
	append usage "${tab_char}imunes \[-e | -eid eid\] \[topology.imn\] - start IMUNES GUI\n"
	append usage "${tab_char}imunes -b \[-e | -eid eid\] \[topology.imn\] - start experiment (batch)\n"
	append usage "${tab_char}imunes -b -e | -eid eid - terminate experiment (batch)\n"

	return $usage
}

proc safePackageRequireSingle { package_require_data } {
	set package_require_options [lassign $package_require_data package_name]
	set package_optional 0
	set package_version ""
	set error_msg ""

	foreach option $package_require_options {
		switch -- [lindex $option 0] {
			"optional" {
				set package_optional 1
			}

			"version" {
				if { [llength $option] != 2 } {
					error "Invalid version option for package $package_name"
				}

				set package_version [lindex $option 1]
			}

			"errorMessage" {
				if { [llength $option] != 2 } {
					error "Invalid errorMessage option for package $package_name"
				}

				set error_msg [lindex $option 1]
			}

			default {
				error "Unknown option '[lindex $option 0]' for package $package_name"
			}
		}
	}

	try {
		if { $package_version == "" } {
			package require $package_name
		} else {
			package require $package_name $package_version
		}
	} on error { result options } {
		sputs stderr "Error loading package $package_name: $result"
		if { $error_msg != "" } {
			sputs stderr "$error_msg"
		}

		if { $package_optional } {
			return -code error $error_msg
		}

		exit 1
	}
}

proc safePackageRequire { plist } {
	foreach p $plist {
		safePackageRequireSingle $p
	}
}

proc safeSourceFile { file } {
	global ROOTDIR LIBDIR all_modules_list
	global isOSfreebsd isOSlinux isOSwin
	try {
		source $file
	} on error { result options } {
		sputs stderr "Error sourcing file $file: $result"
		exit 1
	}
}

proc parseCmdArgs { options usage } {
	global initMode execMode eid_base debug debug_file argv selected_experiment gui
	global printVersion prepareFlag forceFlag
	global max_jobs nodecreate_timeout ifacesconf_timeout nodeconf_timeout
	global remote_error remote rcmd ttyrcmd remote_mux_path
	global escalation_comm rescalation_comm
	global himage himage_args
	global vlink vlink_args
	global hcp hcp_args
	global convert_json

	catch { array set params [::cmdline::getoptions argv $options $usage] } err
	if { $err != "" || $params(h) } {
		sputs stderr $usage
		exit 1
	}

	if { $params(d) } {
		set debug 1
	}

	if { $params(dd) != "" } {
		set debug 1
		set debug_file $params(dd)
		try {
			open $debug_file "w"
		} on ok fd {
			close $fd
		} on error err {
			sputs stderr "Unable to open '$debug_file' for writing: $err"
			set debug_file ""
		}
	}

	if { $params(convert) } {
		set execMode batch
		set convert_json true
		set gui 0

		return
	}

	if { $params(r) != "" || $params(remote) != "" } {
		set remote $params(r)
		if { $params(remote) != "" } {
			set remote $params(remote)
		}

		if { $remote != "" } {
			set remote [string map {"+" " "} $remote]
			set escalation_comm ""
			if { [string match "*/*" $remote] } {
				lassign [split $remote "/"] escalation_comm remote
			}

			set rescalation_comm "sudo -i"
			if { [string match "*%*" $remote] } {
				lassign [split $remote "%"] remote rescalation_comm
			}

			set port_arg ""
			if { [string match "*:*" $remote] } {
				lassign [split $remote ":"] remote remote_port
				set port_arg "-p $remote_port"
			}

			set file_id [file tempfile tmp_path]
			close $file_id
			file delete $tmp_path
			set remote_mux_path "[file dirname $tmp_path]/.imunes-%r@%n"
			exec rm -f $remote_mux_path

			set ssh_args "-o ControlPersist=yes -o ControlMaster=auto"
			append ssh_args " $port_arg $remote $rescalation_comm"
			set rcmd "ssh -o ControlPath=$remote_mux_path $ssh_args"
			set ttyrcmd "ssh -t -o ControlPath=${remote_mux_path}_tty $ssh_args"

			set nodecreate_timeout [expr round($nodecreate_timeout * 2)]
			set nodeconf_timeout [expr round($nodeconf_timeout * 2)]
			set ifacesconf_timeout [expr round($ifacesconf_timeout * 2)]

			sputs "Using remote host '$remote'"
		} else {
			sputs stderr "Remote host not given."
			exit 1
		}
	}

	if { $params(himage) } {
		set gui 0
		set himage true
		set himage_args $argv

		return
	}

	if { $params(vlink) } {
		set gui 0
		set vlink true
		set vlink_args $argv

		return
	}

	if { $params(hcp) } {
		set gui 0
		set hcp true
		set hcp_args $argv

		return
	}

	set fileName [lindex $argv 0]
	if { ! [ string match "*.imn" $fileName ] && $fileName != "" } {
		sputs stderr "File '$fileName' is not an IMUNES .imn file"
		exit 1
	}

	if { $params(i) } {
		set initMode 1
	}

	if { $params(c) || $params(cli) } {
		set gui 0
	}

	if { $params(j) != "" } {
		if { [string is integer $params(j)] } {
			set max_jobs $params(j)
		} elseif { $params(j) != "h" } {
			sputs stderr "Ignoring -j, dynamically calculate number of jobs as \[ncpus/2]"
		}
	}

	if { $params(b) || $params(batch) } {
		if { $params(e) == "" && $params(eid) == "" && $fileName == "" } {
			sputs stderr $usage
			exit 1
		}

		set execMode batch
		set gui 0
	}

	if { $params(e) != "" || $params(eid) != "" } {
		set eid_base $params(e)
		if { $params(eid) != "" } {
			set eid_base $params(eid)
		}
		if { $params(b) || $params(batch) } {
			sputs "Using experiment ID '$eid_base'."
		}

		if { ! [regexp {^[[:alnum:]]+$} $eid_base] } {
			sputs stderr "Experiment ID should only consists of alphanumeric characters."
			exit 1
		}
	}

	if { $params(v) || $params(version) } {
		set printVersion 1
	}

	if { $params(p) || $params(prepare) } {
		set prepareFlag 1
	}

	if { $params(f) || $params(force) } {
		set forceFlag 1
	}

	if { $execMode != "batch" && ($params(a) || $params(attach)) } {
		if { ! [info exists eid_base] } {
			sputs stderr "Experiment ID not given (use -e or -eid)."
			exit 1
		}

		set selected_experiment $eid_base
	}

	if { $params(l) || $params(legacy) } {
		sputs "Running in legacy mode"

		set nodecreate_timeout -1
		set nodeconf_timeout -1
		set ifacesconf_timeout -1
	}
}

proc fetchImunesVersion {} {
	global ROOTDIR LIBDIR imunesVersion imunesChangedDate
	global imunesAdditions
	global CFG_VERSION

	set imunesCommit ""

	set verfile [open "$ROOTDIR/$LIBDIR/VERSION" r]
	set data [read $verfile]
	foreach line [split $data "\n"] {
		if { [string match "VERSION:*" $line] } {
			set imunesVersion [string range $line [expr [string first ":" $line] + 2] end]
		}
		if { [string match "CFG_VERSION:*" $line] } {
			set CFG_VERSION [string range $line [expr [string first ":" $line] + 2] end]
		}
		if { [string match "Commit:*" $line] } {
			set imunesCommit [string range $line [expr [string first ":" $line] + 2] end]
		}
		if { [string match "Last changed:*" $line] } {
			set imunesChangedDate [string range $line [expr [string first ":" $line] + 2] end]
		}
		if { [string match "Additions:*" $line] } {
			set imunesAdditions [string range $line [expr [string first ":" $line] + 2] end]
		}
	}

	if { [string match "*Format*" $imunesCommit] } {
		set imunesChangedDate ""
	} else {
		set imunesVersion "$imunesVersion (git: $imunesCommit)"
		set imunesChangedDate "Last changed: $imunesChangedDate"
	}
}

proc printImunesVersion {} {
	global baseTitle imunesVersion imunesChangedDate imunesAdditions

	sputs "$baseTitle $imunesVersion"
	if { $imunesChangedDate != "" } {
		sputs "$imunesChangedDate"
	}
	if { $imunesAdditions != "" } {
		sputs "Additions: $imunesAdditions"
	}
}

proc setPlatformVariables {} {
	global isOSfreebsd isOSlinux isOSwin remote ttyrcmd rcmd remote_error isOSmac isOSmac_gui
	global nodecreate_timeout nodeconf_timeout ifacesconf_timeout
	global himage vlink hcp

	set os_editor [platform::identify]

	try {
		rexec uname -s
	} on error err {
		if { [string match "*Warning: Permanently added * to the list of known hosts.*" $err] == 1 } {
			set os [rexec uname -s]
			set remote_error ""
		} else {
			set remote_error "Cannot connect to remote '$remote':\n\n$err"
			if { $himage || $vlink || $hcp } {
				sputs stderr $remote_error

				exit 1
			}

			set remote_error "\n\nSwitching to local mode."
			sputs stderr $remote_error

			set os $os_editor
			set rcmd "sh"
			set ttyrcmd "sh -c"

			set nodecreate_timeout [expr round($nodecreate_timeout / 2)]
			set nodeconf_timeout [expr round($nodeconf_timeout / 2)]
			set ifacesconf_timeout [expr round($ifacesconf_timeout / 2)]

			set remote ""
		}
	} on ok os {
		set remote_error ""
	}

	switch -glob -nocase $os {
		"*freebsd*" {
			set isOSfreebsd true
		}
		"*linux*" {
			set isOSlinux true
		}
		"*win*" {
			set isOSwin true
		}
		"*mac*" {
			set isOSmac true
		}
	}

	switch -glob -nocase $os_editor {
		"*mac*" {
			set isOSmac_gui true
		}
	}
}

proc prepareVroot {} {
	global ROOTDIR LIBDIR
	global isOSfreebsd isOSlinux prepareFlag forceFlag

	if { $isOSfreebsd && $forceFlag } {
		catch { exec >@stdout umount /var/imunes/vroot/dev }
		catch { exec >@stdout chflags -R noschg /var/imunes/vroot }
		catch { exec >@stdout rm -fr /var/imunes/vroot }
	}

	if { $isOSlinux && $forceFlag } {
		catch { exec >@stdout docker rmi -f imunes/vroot }
	}

	set curdir [pwd]
	cd $ROOTDIR/$LIBDIR
	catch { exec >@stdout 2>@stdout sh scripts/prepare_vroot.sh }
	cd $curdir
}

proc addToList { list_values elements { add_doubles "" } } {
	if { $elements == {} } {
		return $list_values
	}

	if { $add_doubles != "" } {
		return [concat $list_values $elements]
	}

	foreach element $elements {
		if { $element ni $list_values } {
			lappend list_values $element
		}
	}

	return $list_values
}

proc removeFromList { list_values elements { keep_doubles "" } } {
	if { $elements == {} } {
		return $list_values
	}

	if { $keep_doubles != "" } {
		foreach element $elements {
			set idx [lsearch -exact $list_values $element]
			set list_values [lreplace $list_values $idx $idx]
		}

		return $list_values
	}

	foreach element $elements {
		set list_values [lsearch -not -all -inline -exact $list_values $element]
	}

	return $list_values
}

proc dputs { args } {
	global debug debug_file

	if { ! $debug } {
		return
	}

	set nonewline 0
	if { [lindex $args 0] == "-nonewline" } {
		set nonewline 1
		set args [lrange $args 1 end]
	}

	if { $debug_file != "" } {
		try {
			open $debug_file "a"
		} on ok fd {
		} on error err {
			set debug_file ""
			set fd "stdout"
		}
	} else {
		set fd "stdout"
	}

	if { [llength $args] == 1 } {
		set args [list $fd [join $args]] ;
	}

	lassign $args channel s
	set cmd "puts"
	if { $nonewline } {
		lappend cmd "-nonewline"
	}

	lappend cmd $channel $s

	catch { eval $cmd } err
	if { $err != "" } {
		set debug_file "/dev/null"
	} else {
		flush $fd
	}

	if { $fd != "stdout" } {
		catch { close $fd }
	}
}

proc reloadSources {} {
	global ROOTDIR LIBDIR
	global config_override config_path last_config_file
	global all_modules_list default_node_types execMode
	global isOSlinux isOSfreebsd
	global debug gui

	global cfg_types_dictionary cfg_types_array cfg_types_inner_dictionary cfg_types_dictionary_array

	set cfg_types_dictionary "gui canvases nodes links annotations images"
	set cfg_types_array {}
	set cfg_types_inner_dictionary {}
	set cfg_types_dictionary_array {}

	set all_modules_list {}
	set runnable_node_types {}

	source "$ROOTDIR/$LIBDIR/helpers.tcl"

	catch { namespace delete ::switch_cases }
	namespace eval ::switch_cases {}

	# Runtime libriaries
	foreach file_path [glob -directory $ROOTDIR/$LIBDIR/runtime *.tcl] {
		if {
			[string match -nocase "*linux.tcl" $file_path] != 1 &&
			[string match -nocase "*freebsd.tcl" $file_path] != 1
		} {
			safeSourceFile $file_path
		}
	}

	if { $isOSlinux } {
		safeSourceFile $ROOTDIR/$LIBDIR/runtime/linux.tcl
	} elseif { $isOSfreebsd } {
		safeSourceFile $ROOTDIR/$LIBDIR/runtime/freebsd.tcl
	}

	# Configuration libraries
	foreach file_path [glob -nocomplain -directory $ROOTDIR/$LIBDIR/config *.tcl] {
		safeSourceFile $file_path
	}

	catch { namespace delete ::genericL2 }
	catch { namespace delete ::genericL3 }
	safeSourceFile "$ROOTDIR/$LIBDIR/nodes/generic_l2.tcl"
	safeSourceFile "$ROOTDIR/$LIBDIR/nodes/generic_l3.tcl"

	# Node base libraries
	foreach node_type $default_node_types {
		catch { namespace delete ::[set node_type] }
		safeSourceFile "$ROOTDIR/$LIBDIR/nodes/$node_type.tcl"
	}

	# Node-specific configuration libraries
	foreach file_path [glob -nocomplain -directory $ROOTDIR/$LIBDIR/nodes/config *.tcl] {
		safeSourceFile $file_path
	}

	# Custom nodes
	foreach file_path [glob -nocomplain -directory $ROOTDIR/$LIBDIR/custom_nodes *.tcl] {
		set node_type [file rootname [file tail $file_path]]
		catch { namespace delete ::[set node_type] } err
		safeSourceFile $file_path
	}

	# Custom node-specific configuration libraries
	foreach file_path [glob -nocomplain -directory $ROOTDIR/$LIBDIR/custom_nodes/config *.tcl] {
		safeSourceFile $file_path
	}

	# Read config files
	set config_override "false"
	set last_config_file $config_path
	readConfigFiles
	if { $last_config_file != "" } {
		set config_path $last_config_file
	}

	if { $execMode == "interactive" } {
		if { $gui } {
			safePackageRequire { { Tk { errorMessage "To run the IMUNES GUI, Tk must be installed." } } }
		}

		catch { namespace delete ::genericL2::gui }
		catch { namespace delete ::genericL3::gui }
		safeSourceFile "$ROOTDIR/$LIBDIR/gui/nodes/generic_l2.tcl"
		safeSourceFile "$ROOTDIR/$LIBDIR/gui/nodes/generic_l3.tcl"

		# Node GUI base libraries
		foreach node_type $default_node_types {
			catch { namespace delete ::[set node_type]::gui }
			safeSourceFile "$ROOTDIR/$LIBDIR/gui/nodes/$node_type.tcl"
		}

		# Node-specific GUI configuration libraries
		foreach file_path [glob -nocomplain -directory $ROOTDIR/$LIBDIR/gui/nodes/config *.tcl] {
			safeSourceFile $file_path
		}

		# Custom nodes GUI config
		foreach file_path [glob -nocomplain -directory $ROOTDIR/$LIBDIR/custom_nodes/gui *.tcl] {
			set node_type [file rootname [file tail $file_path]]
			catch { namespace delete ::[set node_type]::gui } err
			safeSourceFile $file_path
		}

		# Custom node-specific GUI configuration libraries
		foreach file_path [glob -nocomplain -directory $ROOTDIR/$LIBDIR/custom_nodes/gui/config *.tcl] {
			safeSourceFile $file_path
		}

		set skip_files "theme.tcl initgui.tcl topogen.tcl debug.tcl"
		foreach file_path [glob -directory $ROOTDIR/$LIBDIR/gui *.tcl] {
			if { [file tail $file_path] ni $skip_files } {
				safeSourceFile $file_path
			}
		}
	}

	safeSourceFile "$ROOTDIR/$LIBDIR/gui/debug.tcl"

	if { $gui } {
		applyOptionsToGUI

		redrawAll
		refreshToolBarNodes
	}

	dputs "Reloaded all sources."
}

proc rexec { args } {
	global rcmd remote max_jobs

	set cmd [list echo {*}$args | {*}$rcmd]

	dputs "CMD: '$cmd'"
	try {
		exec -- {*}$cmd
	} on ok retv {
		return $retv
	} on error err {
		if {
			$remote != ""  &&
			[string match "*mux_client_request_session: session request failed: Session open refused by peer*" $err]
		} {
			return -code error "Too many open connections: use -j flag to decrease max_jobs (current $max_jobs) or increase MaxSessions/MaxStartups on the remote server!"
		}

		return -code error $err
	}
}

proc isOk { args } {
	try {
		rexec {*}$args
	} on ok {} {
		return true
	} on error {} {
		return false
	}
}

proc isNotOk { args } {
	try {
		rexec {*}$args
	} on ok {} {
		return false
	} on error {} {
		return true
	}
}

proc invokeTypeProc { node_type proc_name args } {
	if { [info procs ${node_type}::${proc_name}] != "" } {
		return [${node_type}::${proc_name} {*}$args]
	}

	return ""
}

proc invokeNodeProc { node_id proc_name args } {
	return [invokeTypeProc [getNodeType $node_id] $proc_name {*}$args]
}

# safe puts procedure
proc sputs { args } {
	set flags {}
	foreach arg $args {
		if { [string index $arg 0] != "-" } {
			continue
		}

		lappend flags $arg
		set args [removeFromList $args $arg]
	}

	if { [llength $args] == 1 } {
		set fd "stdout"
	} else {
		set fd [lindex $args 0]
		set args [lrange $args 1 end]
	}

	catch { puts {*}$flags $fd {*}$args }
}

proc show { var_name } {
	upvar $var_name var

	dputs "$var_name '$var'"
}
