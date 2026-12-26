package require Tcl 8.6-

namespace eval llvmtcl {
    namespace export {[A-Za-z]*}
    namespace ensemble create
    namespace eval DebugInfo {
        namespace export *
        namespace ensemble create
    }

    proc _InitPassManagerBuilder {optimizeLevel type pm} {
        puts stderr "WARNING: _InitPassManagerBuilder is broken"
        set bld [PassManagerBuilderCreate]
        PassManagerBuilderSetOptLevel $bld $optimizeLevel
        PassManagerBuilderSetDisableUnrollLoops $bld [expr {$optimizeLevel == 0}]
        if {$optimizeLevel > 1} {
            PassManagerBuilderSetDisableUnrollLoops $bld 0
            PassManagerBuilderUseInlinerWithThreshold $bld [expr {$optimizeLevel > 2 ? 275 : 225 }]
        }
        PassManagerBuilderPopulate${type}PassManager $bld $pm
    }

    proc OptimizeModule {m optimizeLevel} {
        set pm [CreatePassManager]
        try {
            if 0 {
                # TODO: Replace with PassBuilder system...
                _InitPassManagerBuilder $optimizeLevel Module $pm
            }
            RunPassManager $pm $m
        } finally {
            DisposePassManager $pm
        }
    }

    proc OptimizeFunction {m f optimizeLevel} {
        set fpm [CreateFunctionPassManagerForModule $m]
        try {
            if 0 {
                # TODO: Replace with PassBuilder system...
                _InitPassManagerBuilder $optimizeLevel Function $fpm
            }
            InitializeFunctionPassManager $fpm
            RunFunctionPassManager $fpm $f
            FinalizeFunctionPassManager $fpm
        } finally {
            DisposePassManager $fpm
        }
    }

    proc Optimize {m funcList} {
        foreach f $funcList {
            OptimizeFunction $m $f 3
        }
        OptimizeModule $m 3
    }

    proc Execute {m f args} {
        SetTarget $m X86
        lassign [CreateExecutionEngineForModule $m] rt EE msg
        set largs {}
        foreach arg $args {
            lappend largs [CreateGenericValueOfInt [Int32Type] $arg 0]
        }
        set rt [GenericValueToInt [RunFunction $EE $f $largs] 0]
    }

    oo::class create Stack {
        variable bld stack stackPointer constants i32 at
        constructor {builder {size 1000}} {
            namespace path ::llvmtcl
            set bld $builder
            set i32 [Int32Type]
            set at [ArrayType [PointerType [Int8Type] 0] $size]
            set stack [BuildArrayAlloca $bld $at [ConstInt $i32 1 0] ""]
            set stackPointer [BuildAlloca $bld $i32 ""]
            set constants(0) [ConstInt $i32 0 0]
            set constants(1) [ConstInt $i32 1 0]
            set constants(-1) [ConstInt $i32 -1 0]
            BuildStore $bld $constants(0) $stackPointer
        }
        method push {val} {
            # Allocate space for value
            set valt [TypeOf $val]
            set valp [BuildAlloca $bld $valt "push"]
            BuildStore $bld $val $valp
            # Store location on stack
            set tspv [BuildLoad $bld $i32 $stackPointer "push"]
            set stackLoc [BuildGEP $bld $at $stack [list $constants(0) $tspv] "push"]
            BuildStore $bld $valp $stackLoc
            # Update stack pointer
            set tspv [BuildAdd $bld $tspv $constants(1) "push"]
            BuildStore $bld $tspv $stackPointer
        }
        method pop {valt} {
            # Get location from stack and decrement the stack pointer
            set tspv [BuildLoad $bld $i32 $stackPointer "pop"]
            set tspv [BuildAdd $bld $tspv $constants(-1) "pop"]
            BuildStore $bld $tspv $stackPointer
            set stackLoc [BuildGEP $bld $at $stack [list $constants(0) $tspv] "pop"]
            set valp [BuildLoad $bld [PointerType $valt 0] $stackLoc "pop"]
            # Load value
            return [BuildLoad $bld $valt $valp "pop"]
        }
        method top {valt {offset 0}} {
            # Get location from stack
            set tspv [BuildLoad $bld $i32 $stackPointer "top"]
            set tspv [BuildAdd $bld $tspv $constants(-1) "top"]
            set stackLoc [BuildGEP $bld $at $stack [list $constants(0) $tspv] "top"]
            set valp [BuildLoad $bld [PointerType $valt 0] $stackLoc "top"]
            # Load value
            return [BuildLoad $bld $valt $valp "top"]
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

    proc Tcl2LLVM {m procName {functionDeclarationOnly 0}} {
        # TODO: Fix for 9.0 and later
        variable funcar
        variable utils_added
        variable binaryOp
        variable unaryOp
        variable comparison

        set i32 [Int32Type]
        set ptr [PointerType $i32 0]

        if {![info exists utils_added($m)] || !$utils_added($m)} {
            AddTcl2LLVMUtils $m
        }
        # Disassemble the proc
        set dasm [tcl::unsupported::getbytecode proc $procName]
        set VARIABLES [dict get $dasm variables]
        set INSTRUCTIONS [dict get $dasm instructions]
        set LITERALS [dict get $dasm literals]
        set AUX [dict get $dasm auxiliary]

        # Create builder
        set bld [CreateBuilder]
        # Create function
        if {![info exists funcar($m,$procName)]} {
            set argl {}
            foreach varinfo $VARIABLES {
                if {"arg" in [lindex $varinfo 0]} {
                    lappend argl $i32
                }
            }
            set ft [FunctionType $i32 $argl 0]
            set func [AddFunction $m $procName $ft]
            set funcar($m,$procName) $func
        }
        if {$functionDeclarationOnly} {
            return $funcar($m,$procName)
        }
        set func $funcar($m,$procName)
        # Create basic blocks
        set block(0) [AppendBasicBlock $func "block0"]
        set next_is_ipath -1
        foreach {pc instruction} $INSTRUCTIONS {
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
        PositionBuilderAtEnd $bld $block(0)
        set curr_block $block(0)
        # Create stack and stack pointer
        set stack [Stack new $bld]
        # Load arguments into llvm, allocate space for slots
        set n 0
        foreach varinfo $VARIABLES {
            lassign $varinfo flags name
            if {"arg" in $flags} {
                set arg_1 [GetParam $func $n]
                set arg_2 [BuildAlloca $bld $i32 ""]
                BuildStore $bld $arg_1 $arg_2
                set vars($n) $arg_2
                incr n
            } elseif {"scalar" in $flags} {
                set arg_2 [BuildAlloca $bld $i32 ""]
                set vars($n) $arg_2
                incr n
            }
        }
        # Convert Tcl parse output
        set done_done 0
        foreach {pc instruction} $INSTRUCTIONS {
            set opcode [lindex $instruction 0]
            if {[info exists block($pc)]} {
                PositionBuilderAtEnd $bld $block($pc)
                set curr_block $block($pc)
                set done_done 0
            }
            set ends_with_jump($curr_block) 0
            unset -nocomplain tgt
            if {[info exists unaryOp($opcode)]} {
                $stack push [$unaryOp($opcode) $bld [$stack pop $i32] ""]
            } elseif {[info exists binaryOp($opcode)]} {
                set top0 [$stack pop $i32]
                set top1 [$stack pop $i32]
                $stack push [$binaryOp($opcode) $bld $top1 $top0 ""]
            } elseif {[info exists comparison($opcode)]} {
                set top0 [$stack pop $i32]
                set top1 [$stack pop $i32]
                $stack push [BuildIntCast $bld [BuildICmp $bld $comparison($opcode) $top1 $top0 ""] $i32 ""]
            } else {
                switch -exact -- $opcode {
                    "loadScalar" - "loadScalar1" - "loadScalar4" {
                        set idx [string trimleft [lindex $instruction 1] %]
                        $stack push [BuildLoad $bld $ptr $vars($idx) ""]
                    }
                    "storeScalar" - "storeScalar1" - "storeScalar4" {
                        set var_1 [$stack top $i32]
                        set idx [string trimleft [lindex $instruction 1] %]
                        if {[info exists vars($idx)]} {
                            set var_2 $vars($idx)
                        } else {
                            set var_2 [BuildAlloca $bld $i32 ""]
                        }
                        set var_3 [BuildStore $bld $var_1 $var_2]
                        set vars($idx) $var_2
                    }
                    "incrScalar" - "incrScalar4" - "incrScalar1" {
                        set idx [string trimleft [lindex $instruction 1] %]
                        set var $vars($idx)
                        BuildStore $bld [BuildAdd $bld [BuildLoad $bld $i32 $var ""] [$stack top $i32] ""] $var
                    }
                    "incrScalarImm" - "incrScalar1Imm" {
                        set idx [string trimleft [lindex $instruction 1] %]
                        set var $vars($idx)
                        set i [lindex $instruction 2]
                        set s [BuildAdd $bld [BuildLoad $bld $i32 $var ""] [ConstInt $i32 $i 0] ""]
                        $stack push $s
                        BuildStore $bld $s $var
                    }
                    "push" - "push1" - "push4" {
                        set idx [string trimleft [lindex $instruction 1] @]
                        set tval [lindex $LITERALS $idx]
                        if {[string is integer -strict $tval]} {
                            set val [ConstInt $i32 $tval 0]
                        } elseif {[info exists funcar($m,$tval)]} {
                            set val $funcar($m,$tval)
                        } else {
                            set val [ConstInt $i32 0 0]
                        }
                        $stack push $val
                    }
                    "jumpTrue" - "jumpTrue4" - "jumpTrue1" {
                        set tgt [lindex $instruction 1 1]
                        set top [$stack pop $i32]
                        if {[GetIntTypeWidth [TypeOf $top]] == 1} {
                            set cond $top
                        } else {
                            set cond [BuildICmp $bld IntNE $top [ConstInt $i32 0 0] ""]
                        }
                        BuildCondBr $bld $cond $block($tgt) $block($ipath($pc))
                        set ends_with_jump($curr_block) 1
                    }
                    "jumpFalse" - "jumpFalse4" - "jumpFalse1" {
                        set tgt [lindex $instruction 1 1]
                        set top [$stack pop $i32]
                        if {[GetIntTypeWidth [TypeOf $top]] == 1} {
                            set cond $top
                        } else {
                            set cond [BuildICmp $bld IntNE $top [ConstInt $i32 0 0] ""]
                        }
                        BuildCondBr $bld $cond $block($ipath($pc)) $block($tgt)
                        set ends_with_jump($curr_block) 1
                    }
                    "tryCvtToNumeric" {
                        $stack push [$stack pop $i32]
                    }
                    "startCommand" {
                        set tgt [lindex $instruction 1 1]
                        # Otherwise do nothing...
                    }
                    "jump" - "jump4" - "jump1" {
                        set tgt [lindex $instruction 1 1]
                        BuildBr $bld $block($tgt)
                        set ends_with_jump($curr_block) 1
                    }
                    "jumpTable" - "jumpTableNum" {
                        set auxIdx [string trimleft [lindex $instruction 1] ?]
                        set mapping [dict get [lindex $AUX $auxIdx] mapping]
                        set sw [BuildSwitch $bld [$stack pop $i32] $block($ipath($pc)) [dict size $mapping]]
                        dict for {key offset} $mapping {
                            set tgt [expr {$pc + $offset}]
                            AddCase $sw [ConstInt $i32 $key 0] $block($tgt)
                        }
                    }
                    "invokeStk" - "invokeStk4" - "invokeStk1" {
                        set objc [lindex $instruction 1]
                        set objv {}
                        set argl {}
                        for {set i 0} {$i < ($objc-1)} {incr i} {
                            lappend objv [$stack pop $i32]
                            lappend argl $i32
                        }
                        set objv [lreverse $objv]
                        set fptr [$stack pop $ptr]
                        $stack push [BuildCall $bld [FunctionType $i32 $argl 0] $fptr $objv ""]
                    }
                    "pop" {
                        $stack pop $i32
                    }
                    "done" {
                        if {!$done_done} {
                            BuildRet $bld [$stack top $i32]
                            set ends_with_jump($curr_block) 1
                            set done_done 1
                        }
                    }
                    "nop" {
                    }
                    default {
                        error "unknown bytecode '$opcode' in '$instruction'"
                    }
                }
            }
        }
        # Set increment paths
        set maxpc [lindex $INSTRUCTIONS end-1]
        foreach {pc b} [array get block] {
            PositionBuilderAtEnd $bld $b
            if {![info exists ends_with_jump($b)] || !$ends_with_jump($b)} {
                for {set tpc [expr {int($pc) + 1}]} {$tpc <= $maxpc} {incr tpc} {
                    if {[info exists block($tpc)]} {
                        BuildBr $bld $block($tpc)
                        break
                    }
                }
            }
        }
        # Cleanup and return
        $stack destroy
        DisposeBuilder $bld
        return $func
    }

    # Helper functions, should not be called directly

    proc AddTcl2LLVMUtils {m} {
        variable funcar
        variable utils_added
        set bld [CreateBuilder]
        set ft [FunctionType [Int32Type] [list [Int32Type]] 0]
        set func [AddFunction $m "llvm_mathfunc_int" $ft]
        set funcar($m,tcl::mathfunc::int) $func
        set block [AppendBasicBlock $func "block"]
        PositionBuilderAtEnd $bld $block
        BuildRet $bld [GetParam $func 0]
        DisposeBuilder $bld
        set utils_added($m) 1
    }
}
