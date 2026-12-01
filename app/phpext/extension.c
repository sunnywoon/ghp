#include <php.h>
#include "extension.h"
#include "extension_arginfo.h"
#include "_cgo_export.h"

PHP_FUNCTION(ghp_version)
{
	ZEND_PARSE_PARAMETERS_NONE();

	zend_string *result = go_ghp_version();
	if (result != NULL) {
		RETURN_STR(result);
	}
	RETURN_EMPTY_STRING();
}

PHP_FUNCTION(ghp_hello)
{
	zend_string *name = NULL;

	ZEND_PARSE_PARAMETERS_START(0, 1)
		Z_PARAM_OPTIONAL
		Z_PARAM_STR_OR_NULL(name)
	ZEND_PARSE_PARAMETERS_END();

	zend_string *result = go_ghp_hello(name);
	if (result != NULL) {
		RETURN_STR(result);
	}
	RETURN_EMPTY_STRING();
}

zend_module_entry ghp_module_entry = {
	STANDARD_MODULE_HEADER,
	"ghp",
	ext_functions, /* Functions */
	NULL,          /* MINIT */
	NULL,          /* MSHUTDOWN */
	NULL,          /* RINIT */
	NULL,          /* RSHUTDOWN */
	NULL,          /* MINFO */
	"0.1.0",
	STANDARD_MODULE_PROPERTIES
};
