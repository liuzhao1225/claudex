package main

/*
#include <stdint.h>
#include <stdlib.h>
typedef struct { void* ptr; size_t len; } cliproxy_buffer;
typedef struct { uint32_t abi_version; void* host_ctx; void* call; void* free_buffer; } cliproxy_host_api;
typedef int (*call_fn)(char*, uint8_t*, size_t, cliproxy_buffer*);
typedef void (*free_fn)(void*, size_t);
typedef void (*shutdown_fn)(void);
typedef struct { uint32_t abi_version; call_fn call; free_fn free_buffer; shutdown_fn shutdown; } cliproxy_plugin_api;
extern int claudexPluginCall(char*, uint8_t*, size_t, cliproxy_buffer*);
extern void claudexPluginFree(void*, size_t);
extern void claudexPluginShutdown(void);
*/
import "C"

import (
	"encoding/json"
	"unsafe"
)

const abiVersion = 1

func main() {}

//export cliproxy_plugin_init
func cliproxy_plugin_init(_ *C.cliproxy_host_api, plugin *C.cliproxy_plugin_api) C.int {
	if plugin == nil {
		return 1
	}
	plugin.abi_version = abiVersion
	plugin.call = C.call_fn(C.claudexPluginCall)
	plugin.free_buffer = C.free_fn(C.claudexPluginFree)
	plugin.shutdown = C.shutdown_fn(C.claudexPluginShutdown)
	return 0
}

//export claudexPluginCall
func claudexPluginCall(method *C.char, request *C.uint8_t, length C.size_t, response *C.cliproxy_buffer) C.int {
	if response == nil || method == nil {
		return 1
	}
	response.ptr = nil
	response.len = 0
	var raw []byte
	if request != nil && length > 0 {
		raw = C.GoBytes(unsafe.Pointer(request), C.int(length))
	}
	result := handler.call(C.GoString(method), raw)
	encoded, err := json.Marshal(envelope{OK: true, Result: result})
	if err != nil {
		return 1
	}
	pointer := C.CBytes(encoded)
	if pointer == nil {
		return 1
	}
	response.ptr = pointer
	response.len = C.size_t(len(encoded))
	return 0
}

//export claudexPluginFree
func claudexPluginFree(pointer unsafe.Pointer, _ C.size_t) {
	if pointer != nil {
		C.free(pointer)
	}
}

//export claudexPluginShutdown
func claudexPluginShutdown() { handler.reset() }
