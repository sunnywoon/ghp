/* This is a generated file, edit the .stub.php file instead.
 * Stub hash: 7f1039a9123f88928a04d5af19d8b1cae1fb82dc */

ZEND_BEGIN_ARG_WITH_RETURN_TYPE_INFO_EX(arginfo_ghp_version, 0, 0, IS_STRING, 0)
ZEND_END_ARG_INFO()

ZEND_BEGIN_ARG_WITH_RETURN_TYPE_INFO_EX(arginfo_ghp_hello, 0, 0, IS_STRING, 0)
	ZEND_ARG_TYPE_INFO_WITH_DEFAULT_VALUE(0, name, IS_STRING, 1, "null")
ZEND_END_ARG_INFO()

ZEND_FUNCTION(ghp_version);
ZEND_FUNCTION(ghp_hello);

static const zend_function_entry ext_functions[] = {
	ZEND_FE(ghp_version, arginfo_ghp_version)
	ZEND_FE(ghp_hello, arginfo_ghp_hello)
	ZEND_FE_END
};
