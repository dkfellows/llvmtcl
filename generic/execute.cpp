/*
 * execute.cpp --
 *
 *	This file contains the custom bindings used to make it possible to run
 *	code within a Tcl interpreter that interacts with the interpreter.
 *
 * Copyright (c) 2010-2016 Jos Decoster.
 * Copyright (c) 2014-2018 Donal K. Fellows.
 *
 * See the file "license.terms" for information on usage and redistribution of
 * this file, and for a DISCLAIMER OF ALL WARRANTIES.
 */

#include <tcl.h>
#include "llvmtcl.h"
#include "version.h"

/*
 * ------------------------------------------------------------------------
 *
 * CreateGenericValueOfTclInterp --
 *	Implements a Tcl command for mapping the current Tcl interpreter as an
 *	LLVM GenericValue.
 *
 * ------------------------------------------------------------------------
 */

int
CreateGenericValueOfTclInterp(
    ClientData clientData,
    Tcl_Interp *interp,
    int objc,
    Tcl_Obj *const objv[])
{
    if (objc != 1) {
        Tcl_WrongNumArgs(interp, 1, objv, "");
        return TCL_ERROR;
    }

    LLVMGenericValueRef rt = LLVMCreateGenericValueOfPointer(interp);
    Tcl_SetObjResult(interp, SetLLVMGenericValueRefAsObj(interp, rt));
    return TCL_OK;
}
/*
 * ------------------------------------------------------------------------
 *
 * CreateGenericValueOfTclObj --
 *	Implements a Tcl command for mapping a Tcl value as an LLVM
 *	GenericValue.
 *
 * ------------------------------------------------------------------------
 */


int
CreateGenericValueOfTclObj(
    ClientData clientData,
    Tcl_Interp *interp,
    int objc,
    Tcl_Obj *const objv[])
{
    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "val");
        return TCL_ERROR;
    }

    Tcl_IncrRefCount(objv[1]);
    LLVMGenericValueRef rt = LLVMCreateGenericValueOfPointer(objv[1]);
    Tcl_SetObjResult(interp, SetLLVMGenericValueRefAsObj(interp, rt));
    return TCL_OK;
}

/*
 * ------------------------------------------------------------------------
 *
 * GenericValueToTclObj --
 *	Implements a Tcl command for reinterpreting an LLVM GenericValue (of a
 *	Tcl_Obj*) as a Tcl value in the result.
 *
 * ------------------------------------------------------------------------
 */

int
GenericValueToTclObj(
    ClientData clientData,
    Tcl_Interp *interp,
    int objc,
    Tcl_Obj *const objv[])
{
    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "GenVal");
        return TCL_ERROR;
    }

    LLVMGenericValueRef arg = nullptr;
    if (GetLLVMGenericValueRefFromObj(interp, objv[1], arg) != TCL_OK)
        return TCL_ERROR;

    Tcl_Obj *rt = (Tcl_Obj *) LLVMGenericValueToPointer(arg);
    Tcl_SetObjResult(interp, rt);
    return TCL_OK;
}

/*
 * ------------------------------------------------------------------------
 *
 * CallInitialisePackageFunction --
 *	Implements a Tcl command for calling a function (assumed to be a
 *	standard Tcl package initialisation function) within the given
 *	execution engine.
 *
 *	This command may cause the interpreter to crash; it is up to the
 *	caller to ensure that the function will leave the system in a defined
 *	state.
 *
 * ------------------------------------------------------------------------
 */

int
CallInitialisePackageFunction(
    ClientData clientData,
    Tcl_Interp *interp,
    int objc,
    Tcl_Obj *const objv[])
{
    typedef int (*initFunction_t)(Tcl_Interp*);

    if (objc != 3) {
	Tcl_WrongNumArgs(interp, 1, objv, "EE F");
	return TCL_ERROR;
    }

    llvm::ExecutionEngine *engine;
    if (GetEngineFromObj(interp, objv[1], engine) != TCL_OK)
	return TCL_ERROR;
    llvm::Function *function;
    if (GetValueFromObj(interp, objv[2],
	    "can only initialise using a function", function) != TCL_OK)
	return TCL_ERROR;

    auto address = engine->getFunctionAddress(function->getName().str());
    auto initFunction = reinterpret_cast<initFunction_t>(address);
    if (initFunction == nullptr) {
	SetStringResult(interp, "no address for initialiser");
	return TCL_ERROR;
    }

    return initFunction(interp);
}

/*
 * ------------------------------------------------------------------------
 *
 * RunSimpleFunction --
 *	Runs a SIMPLE function (0 to 5 integer arguments, integer result).
 *
 * ------------------------------------------------------------------------
 */
int
RunSimpleFunction(
    ClientData clientData,
    Tcl_Interp *interp,
    int objc,
    Tcl_Obj *const objv[])
{
    if (argc < 3 || argc > 8) {
	Tcl_WrongNumArgs(interp, argv, 1, "EE Function ...");
	return TCL_ERROR;
    }

    llvm::ExecutionEngine *engine;
    if (GetEngineFromObj(interp, objv[1], engine) != TCL_OK)
	return TCL_ERROR;
    llvm::Function *function;
    if (GetValueFromObj(interp, objv[2],
	    "can only call a function", function) != TCL_OK)
	return TCL_ERROR;
    auto addr = engine->getFunctionAddress(function->getName().str());
    if (!addr) {
	Tcl_SetObjResult(interp, Tcl_ObjPrintf(
		"no address for %s", function->getName().str()));
	return TCL_ERROR;
    }

    int result = 0, a[5] = {0, 0, 0, 0, 0};
    for (int i = 0; i + 3 < argc; i++)
	if (Tcl_GetIntFromObj(interp, objv[i + 3], &a[i]) != TCL_OK)
	    return TCL_ERROR;
    switch (argc - 3) {
    case 0: {
	typedef int (*ft)(void);
	result = reinterpret_cast<ft>(addr)();
	break;
    }
    case 1: {
	typedef int (*ft)(int);
	result = reinterpret_cast<ft>(addr)(a[0]);
	break;
    }
    case 2: {
	typedef int (*ft)(int, int);
	result = reinterpret_cast<ft>(addr)(a[0], a[1]);
	break;
    }
    case 3: {
	typedef int (*ft)(int, int, int);
	result = reinterpret_cast<ft>(addr)(a[0], a[1], a[2]);
	break;
    }
    case 4: {
	typedef int (*ft)(int, int, int, int);
	result = reinterpret_cast<ft>(addr)(a[0], a[1], a[2], a[3]);
	break;
    }
    case 5: {
	typedef int (*ft)(int, int, int, int, int);
	result = reinterpret_cast<ft>(addr)(a[0], a[1], a[2], a[3], a[4]);
	break;
    }
    default:
	Tcl_WrongNumArgs(interp, argv, 1, "EE Function ...");
	return TCL_ERROR;
    }
    Tcl_SetObjResult(interp, Tcl_NewIntObj(result));
    return TCL_OK;
}

/*
 * Local Variables:
 * mode: c++
 * c-basic-offset: 4
 * fill-column: 78
 * tab-width: 8
 * End:
 */
