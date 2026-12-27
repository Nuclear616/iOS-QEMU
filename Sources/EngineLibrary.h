/*
 * What both emulators in this app need from it: a copy of themselves that has not run yet, and memory for the
 * code that they generate.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef ENGINE_LIBRARY_H
#define ENGINE_LIBRARY_H

#include <stdbool.h>
#include <stddef.h>

typedef struct {
    const char *name;
    void **function;
} engine_symbol;

typedef struct {
    const char *name;
    const engine_symbol *symbols;
    size_t symbol_count;
    bool is_loaded;
    bool is_used;
    unsigned used_count; /* How many files of it have been tried */
} engine_library;

/*
 * Loads the framework of this name, unless it already is, and looks its functions up. QEMU cannot be initialized
 * twice. So after is_used got set, this loads another copy of it, which has variables of its own.
 */
bool engine_library_load(engine_library *library, char *error_message, size_t error_capacity);

/*
 * Room for generated code, the same for as long as the app runs. When it is full, the engine throws all of it away and
 * starts over: iOS 10 and its many background programs fill 128 MB within seconds. With 512 MB, some iPhones are said
 * to stop at the first instruction. Phones on which iOS leaves an app little memory get by with less, since most of
 * it is for the emulated device.
 */
size_t engine_code_size(void);

/*
 * Memory that is mapped twice, once to be executed and once to be written. All engines use the same, one after
 * the other: since iOS 26, only a debugger can make memory executable, and that one leaves after the first time.
 * Taking it fails while another engine has it.
 */
bool engine_take_code_memory(void **executable, void **writable, char *error_message, size_t error_capacity);
void engine_return_code_memory(void);

/*
 * Who gets a socket for each web page that the browser of a device asks for, or NULL. Set it before a device starts.
 * It is called on any thread, and returns false if it doesn't want the socket. See qemu_ios_set_page_opener in the
 * engines.
 */
typedef bool (*engine_page_opener)(int socket);
void engine_set_page_opener(engine_page_opener opener);
engine_page_opener engine_get_page_opener(void);

/* Writes the message, and returns false. */
bool engine_fail(char *error_message, size_t error_capacity, const char *format, ...)
    __attribute__((format(printf, 3, 4)));

#endif
