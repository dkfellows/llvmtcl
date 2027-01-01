package require Tcl 8.6-

namespace eval llvmtcl {
    namespace export {[A-Za-z]*}
    namespace ensemble create
    namespace eval DebugInfo {
        namespace export *
        namespace ensemble create
    }
    # The host target.
    variable TARGET_TRIPLE [GetHostTriple]

    proc _WithOptions {pboVar options script} {
        # Set up the environment for running optimisation passes.
        variable TARGET_TRIPLE
        upvar 1 $pboVar pbo
        set OPTIONS {
            -callgraphprofile -debuglogging
            -forgetallscevinloopunroll -inlinerthreshold
            -licmmssanoaccforpromotioncap -licmmssaoptcap
            -loopinterleaving -loopunrolling -loopvectorization
            -mergefunctions -slpvectorization -verifyeach
        }
        set pbo [CreatePassBuilderOptions]
        foreach {opt value} $options {
            switch [::tcl::prefix match $OPTIONS $opt] {
                -PassBuilderOptionsSetAAPipeline {
                    PassBuilderOptionsSetAAPipeline $pbo $value
                }
                -callgraphprofile {
                    PassBuilderOptionsSetCallGraphProfile $pbo $value
                }
                -debuglogging {
                    PassBuilderOptionsSetDebugLogging $pbo $value
                }
                -forgetallscevinloopunroll {
                    PassBuilderOptionsSetForgetAllSCEVInLoopUnroll $pbo $value
                }
                -inlinerthreshold {
                    PassBuilderOptionsSetInlinerThreshold $pbo $value
                }
                -licmmssanoaccforpromotioncap {
                    PassBuilderOptionsSetLicmMssaNoAccForPromotionCap $pbo $value
                }
                -licmmssaoptcap {
                    PassBuilderOptionsSetLicmMssaOptCap $pbo $value
                }
                -loopinterleaving {
                    PassBuilderOptionsSetLoopInterleaving $pbo $value
                }
                -loopunrolling {
                    PassBuilderOptionsSetLoopUnrolling $pbo $value
                }
                -loopvectorization {
                    PassBuilderOptionsSetLoopVectorization $pbo $value
                }
                -mergefunctions {
                    PassBuilderOptionsSetMergeFunctions $pbo $value
                }
                -slpvectorization {
                    PassBuilderOptionsSetSLPVectorization $pbo $value
                }
                -verifyeach {
                    PassBuilderOptionsSetVerifyEach $pbo $value
                }
                default {
                    error "No such option: $opt"
                }
            }
        }
        try {
            uplevel 1 $script
        } finally {
            DisposePassBuilderOptions $pbo
        }
    }
    proc OptimizeModule {m optimizeLevel args} {
        # Optimise a whole module.
        variable TARGET_TRIPLE
        if {![string is integer -strict $optimizeLevel]} {
            return -code error "optimizeLevel must be an integer"
        }
        set tm [MakeTargetMachine $TARGET_TRIPLE]
        _WithOptions pbo $args {
            RunPasses $m default<O$optimizeLevel> $tm $pbo
        }
    }

    proc OptimizeFunction {f optimizeLevel args} {
        # Optimise an individual function. DISABLED FOR NOW.
        variable TARGET_TRIPLE
        if {![string is integer -strict $optimizeLevel]} {
            return -code error "optimizeLevel must be an integer"
        }
        set tm [MakeTargetMachine $TARGET_TRIPLE]
        _WithOptions pbo $args {
            # Enable this when the required underlying command is defined.
            if {[info commands ::llvmtcl::RunPassesOnFunction] ne ""} {
                RunPassesOnFunction $f default<O$optimizeLevel> $tm $pbo
            }
        }
    }

    proc Optimize {m funcList args} {
        # Optimise a module, with particular focus on specific functions.
        if {![llength $funcList]} {
            # List the functions in the module
            lappend funcList [set f [GetFirstFunction $m]]
            for {set last [GetLastFunction $m]} {$f ne $last} {} {
                lappend funcList [set f [GetNextFunction $f]]
            }
        }
        foreach f $funcList {
            if {$m ne [GetGlobalParent $f]} {
                error "Inconsistent parentage for $f"
            }
            OptimizeFunction $f 3 {*}$args
        }
        OptimizeModule $m 3 {*}$args
    }

    proc ExecutionEngine {m} {
        # Create an execution engine for a module.
        lassign [CreateExecutionEngineForModule $m] rt EE msg
        if {$rt} {
            return -code error $msg
        }
        return $EE
    }

    proc Execute {f args} {
        # Execute a function.
        variable TARGET_TRIPLE
        set m [GetGlobalParent $f]
        SetTarget $m $TARGET_TRIPLE
        RunSimpleFunction [ExecutionEngine $m] $f {*}$args
        # set largs [lmap arg $args {CreateGenericValueOfInt [Int32Type] $arg 0}]
        # return [GenericValueToInt [RunFunction $EE $f $largs] 0]
    }

    oo::class create _Stack {
        # Implementation of a stack; needs an estimate of the stack depth, but
        # as long as it is big enough (and can be a massive overestimate), it
        # will do.
        variable bld stack stackPointer constants int ptr at
        constructor {builder {size 1000}} {
            namespace path ::llvmtcl
            set bld $builder
            set int [Int32Type]
            set ptr [PointerType $int 0]
            set constants(0) [ConstInt $int 0 0]
            set constants(1) [ConstInt $int 1 0]
            set constants(-1) [ConstInt $int -1 0]
            set at [ArrayType $ptr $size]
            set stack [BuildArrayAlloca $bld $at $constants(1) "stack"]
            set stackPointer [BuildAlloca $bld $int "stackPointer"]
            BuildStore $bld $constants(0) $stackPointer
        }
        method push {val} {
            # Allocate space for value
            set valp [BuildAlloca $bld [TypeOf $val] "push"]
            BuildStore $bld $val $valp
            # Store location on stack
            set tspv [BuildLoad $bld $int $stackPointer "sp"]
            set stackLoc [BuildGEP $bld $at $stack [list $constants(0) $tspv] "push"]
            BuildStore $bld $valp $stackLoc
            # Update stack pointer
            set tspv [BuildAdd $bld $tspv $constants(1) "sp"]
            BuildStore $bld $tspv $stackPointer
        }
        method pop {valt {name pop}} {
            # Get location from stack and decrement the stack pointer
            set tspv [BuildLoad $bld $int $stackPointer "sp"]
            set tspv [BuildAdd $bld $tspv $constants(-1) "sp"]
            BuildStore $bld $tspv $stackPointer
            set stackLoc [BuildGEP $bld $at $stack [list $constants(0) $tspv] "pop"]
            set valp [BuildLoad $bld $ptr $stackLoc "pop"]
            # Load value
            return [BuildLoad $bld $valt $valp $name]
        }
        method top {valt {offset 0} {name top}} {
            # Get location from stack
            set tspv [BuildLoad $bld $int $stackPointer "sp"]
            set tspv [BuildAdd $bld $tspv $constants(-1) "sp"]
            set stackLoc [BuildGEP $bld $at $stack [list $constants(0) $tspv] "top"]
            set valp [BuildLoad $bld $ptr $stackLoc "top"]
            # Load value
            return [BuildLoad $bld $valt $valp $name]
        }
    }

    variable binaryOp
    array set binaryOp {
        bitor BuildXor
        bitxor BuildOr
        bitand BuildAnd
        lshift BuildShl
        rshift BuildAShr
        add BuildAdd
        sub BuildSub
        mult BuildMul
        div BuildSDiv
        mod BuildSRem
    }

    variable unaryOp
    array set unaryOp {
        uminus BuildNeg
        bitnot BuildNot
    }

    variable comparison
    array set comparison {
        eq IntEQ
        neq IntNE
        lt IntSLT
        gt IntSGT
        le IntSLE
        ge IntGE
    }

    oo::class create _OpcodeHandlers {
        # Most of the code to translate Tcl opcodes, with some isolation for sanity.
        variable bld stack int ptr
        constructor {builder stackframe intType ptrType} {
            namespace path ::llvmtcl
            set bld $builder
            set stack $stackframe
            set int $intType
            set ptr $ptrType
        }

        method unary {operator} {
            $stack push [$operator $bld [$stack pop $int] ""]
        }
        method binary {operator} {
            set top0 [$stack pop $int]
            set top1 [$stack pop $int]
            $stack push [$operator $bld $top1 $top0 ""]
        }
        method comparison {comparator} {
            set top0 [$stack pop $int]
            set top1 [$stack pop $int]
            $stack push [BuildIntCast $bld [BuildICmp $bld $comparator $top1 $top0 ""] $int ""]
        }

        method load {instruction} {
            upvar 1 vars v
            set idx [string trimleft [lindex $instruction 1] %]
            $stack push [BuildLoad $bld $ptr $v($idx) ""]
        }
        method store {instruction} {
            upvar 1 vars v
            set val [$stack top $int]
            set idx [string trimleft [lindex $instruction 1] %]
            if {[info exists v($idx)]} {
                set var $v($idx)
            } else {
                set var [BuildAlloca $bld $int ""]
            }
            BuildStore $bld $val $var
            set v($idx) $var
        }
        method incr {instruction} {
            upvar 1 vars v
            set idx [string trimleft [lindex $instruction 1] %]
            set var $v($idx)
            BuildStore $bld [BuildAdd $bld [BuildLoad $bld $int $var ""] [$stack top $int] ""] $var
        }
        method incr-immediate {instruction} {
            upvar 1 vars v
            set idx [string trimleft [lindex $instruction 1] %]
            set var $v($idx)
            set i [lindex $instruction 2]
            set s [BuildAdd $bld [BuildLoad $bld $int $var ""] [ConstInt $int $i 0] ""]
            $stack push $s
            BuildStore $bld $s $var
        }

        method push {instruction} {
            upvar 1 LITS LITS funcar funcar m m
            set idx [string trimleft [lindex $instruction 1] @]
            set tval [lindex $LITS $idx]
            if {[string is integer -strict $tval]} {
                set val [ConstInt $int $tval 0]
            } elseif {[info exists funcar($m,$tval)]} {
                set val $funcar($m,$tval)
            } else {
                set val [ConstInt $int 0 0]
            }
            $stack push $val
        }

        method br {instruction} {
            upvar 1 block b
            set tgt [lindex $instruction 1 1]
            BuildBr $bld $b($tgt)
        }
        method condBr {instruction mode next} {
            upvar 1 block b
            set tgt [lindex $instruction 1 1]
            set top [$stack pop $int]
            if {[GetIntTypeWidth [TypeOf $top]] == 1} {
                set cond $top
            } else {
                set cond [BuildICmp $bld IntNE $top [ConstInt $int 0 0] ""]
            }
            if {$mode} {
                BuildCondBr $bld $cond $b($tgt) $b($next)
            } else {
                BuildCondBr $bld $cond $b($next) $b($tgt)
            }
        }
        method switch {pc instruction next} {
            upvar 1 AUX AUX block b
            set auxIdx [string trimleft [lindex $instruction 1] ?]
            set mapping [dict get [lindex $AUX $auxIdx] mapping]
            set sw [BuildSwitch $bld [$stack pop $int] $b($next) [dict size $mapping]]
            dict for {key offset} $mapping {
                set tgt [expr {$pc + $offset}]
                AddCase $sw [ConstInt $int $key 0] $b($tgt)
            }
        }

        method invoke {instruction} {
            set argc [expr {[lindex $instruction 1] - 1}]
            # set arguments [lmap i [lseq $argc] {$stack pop $int}]
            set arguments [list]
            for {set i 0} {$i < $argc} {incr i} {
                lappend arguments [$stack pop $int]
            }
            set arguments [lreverse $arguments]
            set ftyp [FunctionType $int [lrepeat $argc $int] 0]
            set fptr [$stack pop $ptr]
            $stack push [BuildCall $bld $ftyp $fptr $arguments ""]
        }
    }

    proc Tcl2LLVM {m procName {functionDeclarationOnly 0} {intWidth 32}} {
        # TODO: Fix for 9.0 and later
        variable funcar
        variable utils_added
        variable binaryOp
        variable unaryOp
        variable comparison

        set int [IntType $intWidth]
        set ptr [PointerType $int 0]

        if {![info exists utils_added($m)] || !$utils_added($m)} {
            _add-utils $m
        }
        # Disassemble the proc, with name resolution in the caller's context.
        set dasm [uplevel 1 [list ::tcl::unsupported::getbytecode proc $procName]]
        dict update dasm \
            variables VARS instructions INSTS literals LITS auxiliary AUX {}

        puts =========INIT:$procName=========
        # Create builder
        set bld [CreateBuilder]
        # Create function
        if {![info exists funcar($m,$procName)]} {
            set argl [lmap varinfo $VARS {
                if {"arg" ni [lindex $varinfo 0]} continue
                set int
            }]
            set ft [FunctionType $int $argl 0]
            set func [AddFunction $m $procName $ft]
            set funcar($m,$procName) $func
        }
        if {$functionDeclarationOnly} {
            return $funcar($m,$procName)
        }
        set func $funcar($m,$procName)
        puts =========DECL:$func=========
        _make-blocks $INSTS $AUX $func
        array set terminated {}
        PositionBuilderAtEnd $bld $block(0)
        set curr_block $block(0)
        # Create stack and stack pointer
        set stack [_Stack new $bld]
        # Load arguments into llvm, allocate space for slots
        _init-vars $bld $func $VARS $int
        # Convert Tcl parse output
        set ops [_OpcodeHandlers new $bld $stack $int $ptr]
        puts =========PRE:[dict size $INSTS]=========
        dict for {pc instruction} $INSTS {
            set opcode [lindex $instruction 0]
            if {[info exists block($pc)]} {
                PositionBuilderAtEnd $bld $block($pc)
                set curr_block $block($pc)
            }
            set terminated($curr_block) 0
            switch -exact -- $opcode {
                "loadScalar" - "loadScalar1" - "loadScalar4" {
                    $ops load $instruction
                }
                "storeScalar" - "storeScalar1" - "storeScalar4" {
                    $ops store $instruction
                }
                "incrScalar" - "incrScalar4" - "incrScalar1" {
                    $ops incr $instruction
                }
                "incrScalarImm" - "incrScalar1Imm" {
                    $ops incr-immediate $instruction
                }
                "push" - "push1" - "push4" {
                    $ops push $instruction
                }
                "jumpTrue" - "jumpTrue4" - "jumpTrue1" {
                    $ops condBr $instruction true $ipath($pc)
                    set terminated($curr_block) 1
                }
                "jumpFalse" - "jumpFalse4" - "jumpFalse1" {
                    $ops condBr $instruction false $ipath($pc)
                    set terminated($curr_block) 1
                }
                "tryCvtToNumeric" {
                    $stack push [$stack pop $int]
                }
                "startCommand" {
                    set tgt [lindex $instruction 1 1]
                    # Otherwise do nothing...
                }
                "jump" - "jump4" - "jump1" {
                    $ops br $instruction
                    set terminated($curr_block) 1
                }
                "jumpTable" - "jumpTableNum" {
                    $ops switch $pc $instruction $ipath($pc)
                    set terminated($curr_block) 1
                }
                "invokeStk" - "invokeStk4" - "invokeStk1" {
                    $ops invoke $instruction
                }
                "pop" {
                    $stack pop $int
                }
                "done" {
                    if {!$terminated($curr_block)} {
                        BuildRet $bld [$stack top $int]
                        set terminated($curr_block) 1
                    }
                }
                "nop" {
                }
                default {
                    if {[info exists unaryOp($opcode)]} {
                        $ops unary $unaryOp($opcode)
                    } elseif {[info exists binaryOp($opcode)]} {
                        $ops binary $binaryOp($opcode)
                    } elseif {[info exists comparison($opcode)]} {
                        $ops comparison $comparison($opcode)
                    } else {
                        error "unknown bytecode '$opcode' in '$instruction'"
                    }
                }
            }
        }
        $ops destroy
        puts =========POST:$procName=========
        # Set increment paths
        _close-blocks $bld [lindex $INSTS end-1]
        # Cleanup and return
        $stack destroy
        DisposeBuilder $bld
        puts =========DONE:$procName=========
        return $func
    }

    # Helper functions, should not be called directly

    proc _make-blocks {INSTS AUX func} {
        # Create basic blocks.
        upvar 1 block block ipath ipath
        set block(0) [AppendBasicBlock $func "block0"]
        set next_is_ipath -1
        foreach {pc instruction} $INSTS {
            set opcode [lindex $instruction 0]
            if {$next_is_ipath >= 0} {
                if {![info exists block($pc)]} {
                    set block($pc) [AppendBasicBlock $func "block$pc"]
                }
                set ipath($next_is_ipath) $pc
                set next_is_ipath -1
            }
            switch -glob -- $opcode {
                jumpTable* {
                    set auxIdx [string trimleft [lindex $instruction 1] ?]
                    dict for {- offset} [dict get [lindex $AUX $auxIdx] mapping] {
                        set tgt [expr {$pc + $offset}]
                        if {![info exists block($tgt)]} {
                            set block($tgt) [AppendBasicBlock $func "block$tgt"]
                        }
                    }
                    set next_is_ipath $pc
                }
                jump* - startCommand {
                    lassign [lindex $instruction 1] operandType tgt
                    if {$operandType ne "pc"} {
                        error "unexpected operand in jump"
                    }
                    if {![info exists block($tgt)]} {
                        set block($tgt) [AppendBasicBlock $func "block$tgt"]
                    }
                    set next_is_ipath $pc
                }
            }
        }
    }
    proc _close-blocks {bld maxpc} {
        # Set increment paths.
        upvar 1 block block terminated terminated
        foreach {pc b} [array get block] {
            if {![info exists terminated($b)] || !$terminated($b)} {
                for {set tpc [expr {int($pc) + 1}]} {$tpc <= $maxpc} {incr tpc} {
                    if {[info exists block($tpc)]} {
                        PositionBuilderAtEnd $bld $b
                        BuildBr $bld $block($tpc)
                        break
                    }
                }
            }
        }
    }
    proc _init-vars {bld func VARS int} {
        # Load arguments into llvm slots.
        upvar 1 vars vars
        set n 0
        foreach varinfo $VARS {
            lassign $varinfo flags name
            if {"arg" in $flags} {
                set arg_1 [GetParam $func $n]
                set arg_2 [BuildAlloca $bld $int ""]
                BuildStore $bld $arg_1 $arg_2
                set vars($n) $arg_2
                incr n
            } elseif {"scalar" in $flags} {
                set arg_2 [BuildAlloca $bld $int ""]
                set vars($n) $arg_2
                incr n
            } else {
                # Other types of variable aren't handled...
                return -code error "Unhandled variable type for '$name'"
            }
        }
    }

    proc _add-utils {module} {
        # Add various utility functions.
        variable funcar
        variable utils_added
        set bld [CreateBuilder]

        set ft [FunctionType [Int32Type] [list [Int32Type]] 0]
        set func [AddFunction $module "llvm_mathfunc_int" $ft]
        set funcar($module,tcl::mathfunc::int) $func

        # int() is a trivial function that just returns its argument.
        set block [AppendBasicBlock $func "block"]
        PositionBuilderAtEnd $bld $block
        BuildRet $bld [GetParam $func 0]
        DisposeBuilder $bld

        set utils_added($module) 1
    }
}
