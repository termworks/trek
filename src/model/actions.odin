package model

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

Action :: enum {
	New_File,
	New_Folder,
	Rename,
	Batch_Rename,
	Delete,
	Batch_Delete,
	Copy_Path,
	Copy_Relative_Path,
	Stage_Changes,
	Unstage_Changes,
	Discard_Changes,
	Commit,
	Change_Folder,
	Lua,
}

Menu_Entry :: struct {
	id:     string,
	label:  string,
	action: Action,
	danger: bool,
}

tree_menu :: proc(is_dir, in_repo: bool) -> []Menu_Entry {
	if is_dir && in_repo {
		return TREE_DIR_GIT_MENU[:]
	}
	if is_dir do return TREE_DIR_MENU[:]
	if in_repo do return TREE_FILE_GIT_MENU[:]
	return TREE_FILE_MENU[:]
}

TREE_FILE_MENU := [?]Menu_Entry{
	{id = "rename", label = "Rename", action = .Rename},
	{id = "delete", label = "Delete", action = .Delete, danger = true},
	{id = "copy-path", label = "Copy Path", action = .Copy_Path},
	{id = "copy-relative", label = "Copy Relative Path", action = .Copy_Relative_Path},
}

TREE_FILE_GIT_MENU := [?]Menu_Entry{
	{id = "stage", label = "Stage Changes", action = .Stage_Changes},
	{id = "rename", label = "Rename", action = .Rename},
	{id = "delete", label = "Delete", action = .Delete, danger = true},
	{id = "copy-path", label = "Copy Path", action = .Copy_Path},
	{id = "copy-relative", label = "Copy Relative Path", action = .Copy_Relative_Path},
}

TREE_DIR_MENU := [?]Menu_Entry{
	{id = "new-file", label = "New File", action = .New_File},
	{id = "new-folder", label = "New Folder", action = .New_Folder},
	{id = "rename", label = "Rename", action = .Rename},
	{id = "delete", label = "Delete", action = .Delete, danger = true},
	{id = "copy-path", label = "Copy Path", action = .Copy_Path},
	{id = "copy-relative", label = "Copy Relative Path", action = .Copy_Relative_Path},
	{id = "change-folder", label = "Change Folder", action = .Change_Folder},
}

TREE_DIR_GIT_MENU := [?]Menu_Entry{
	{id = "new-file", label = "New File", action = .New_File},
	{id = "new-folder", label = "New Folder", action = .New_Folder},
	{id = "stage", label = "Stage Changes", action = .Stage_Changes},
	{id = "rename", label = "Rename", action = .Rename},
	{id = "delete", label = "Delete", action = .Delete, danger = true},
	{id = "copy-path", label = "Copy Path", action = .Copy_Path},
	{id = "copy-relative", label = "Copy Relative Path", action = .Copy_Relative_Path},
	{id = "change-folder", label = "Change Folder", action = .Change_Folder},
}

CHANGES_UNSTAGED_MENU := [?]Menu_Entry{
	{id = "stage", label = "Stage Changes", action = .Stage_Changes},
	{id = "discard", label = "Discard Changes", action = .Discard_Changes, danger = true},
}

CHANGES_STAGED_MENU := [?]Menu_Entry{
	{id = "unstage", label = "Unstage Changes", action = .Unstage_Changes},
}

validate_name :: proc(name: string) -> (string, bool) {
	if name == "" do return "name cannot be empty", false
	if name == "." || name == ".." do return "name cannot be . or ..", false
	for byte in transmute([]byte)(name) {
		if byte == 0 || os.is_path_separator(byte) do return "name cannot contain a path separator", false
	}
	return "", true
}

create_file :: proc(path: string) -> os.Error {
	file, err := os.open(path, {.Write, .Create, .Excl})
	if err != nil do return err
	os.close(file)
	return nil
}

create_folder :: proc(path: string) -> os.Error {
	return os.make_directory(path)
}

rename_entry :: proc(old_path, new_path: string) -> os.Error {
	return os.rename(old_path, new_path)
}

delete_entry :: proc(path: string) -> os.Error {
	return os.remove_all(path)
}

MAX_COPY_DEPTH :: 64

copy_file_bytes :: proc(src_path, dst_path: string) -> os.Error {
	src_file, rerr := os.open(src_path, {.Read})
	if rerr != nil do return rerr
	defer os.close(src_file)

	dst_file, werr := os.open(dst_path, {.Write, .Create, .Excl})
	if werr != nil do return werr
	defer os.close(dst_file)

	buf: [65536]byte
	for {
		n, err := os.read(src_file, buf[:])
		if n > 0 {
			written := 0
			for written < n {
				wn, we := os.write(dst_file, buf[written:n])
				if we != nil {
					_ = os.remove(dst_path)
					return we
				}
				if wn <= 0 {
					_ = os.remove(dst_path)
					return .Unknown
				}
				written += wn
			}
		}
		if err != nil {
			if err == .EOF do break
			_ = os.remove(dst_path)
			return err
		}
		if n == 0 do break
	}
	return nil
}

copy_dir_recursive :: proc(src_dir, dst_dir: string, depth := 0) -> os.Error {
	if depth >= MAX_COPY_DEPTH do return .Invalid_Path
	if mk_err := os.make_directory(dst_dir); mk_err != nil do return mk_err
	entries, read_err := os.read_all_directory_by_path(src_dir, context.allocator)
	if read_err != nil do return read_err
	defer os.file_info_slice_delete(entries, context.allocator)
	for entry in entries {
		if entry.type == .Symlink do continue
		child_src, err_s := filepath.join({src_dir, entry.name}, context.allocator)
		if err_s != nil do return .Invalid_Path
		child_dst, err_d := filepath.join({dst_dir, entry.name}, context.allocator)
		if err_d != nil {
			delete(child_src)
			return .Invalid_Path
		}
		defer delete(child_src)
		defer delete(child_dst)
		if entry.type == .Directory {
			if err := copy_dir_recursive(child_src, child_dst, depth + 1); err != nil do return err
		} else if entry.type == .Regular {
			if err := copy_file_bytes(child_src, child_dst); err != nil do return err
		}
	}
	return nil
}

copy_entry_into :: proc(src_path, dst_dir: string) -> (string, bool) {
	info, err := os.lstat(src_path, context.allocator)
	if err != nil do return "source does not exist", false
	defer os.file_info_delete(info, context.allocator)
	if info.type == .Symlink do return "refusing to copy symlink", false

	base := filepath.base(src_path)
	if base == "" || base == "." || base == ".." do return "invalid source name", false
	dst_path, join_err := filepath.join({dst_dir, base}, context.allocator)
	if join_err != nil do return "invalid destination path", false
	defer delete(dst_path)

	if dst_path == src_path do return "same source and destination", false
	if existing, ex_err := os.lstat(dst_path, context.allocator); ex_err == nil {
		os.file_info_delete(existing, context.allocator)
		return "destination already exists", false
	}

	if info.type == .Directory {
		if path_within(src_path, dst_dir) do return "cannot copy folder into itself", false
		if cp_err := copy_dir_recursive(src_path, dst_path, 0); cp_err != nil do return "could not copy folder", false
		return "", true
	}
	if cp_err := copy_file_bytes(src_path, dst_path); cp_err != nil do return "could not copy file", false
	return "", true
}

// Compute the target basename for one item in a batch rename.
// Supports `find/replace`, `{n}` sequential patterns (preserving extension if omitted),
// or a plain prefix when neither separator nor `{n}` is present.
batch_rename_name :: proc(old_base, spec: string, index: int, allocator := context.allocator) -> (string, bool) {
	if old_base == "" || spec == "" do return "", false
	if slash := strings.index_byte(spec, '/'); slash >= 0 {
		find := spec[:slash]
		repl := spec[slash + 1:]
		if find == "" do return "", false
		at := strings.index(old_base, find)
		if at < 0 do return strings.clone(old_base, allocator), true
		out := strings.concatenate({old_base[:at], repl, old_base[at + len(find):]}, allocator)
		if _, ok := validate_name(out); !ok {
			delete(out, allocator)
			return "", false
		}
		return out, true
	}
	if strings.contains(spec, "{n}") {
		num := fmt.tprintf("%d", index)
		replaced, _ := strings.replace_all(spec, "{n}", num, context.temp_allocator)
		out: string
		if !strings.contains_rune(spec, '.') {
			ext := filepath.ext(old_base)
			out = strings.concatenate({replaced, ext}, allocator)
		} else {
			out = strings.clone(replaced, allocator)
		}
		if _, ok := validate_name(out); !ok {
			delete(out, allocator)
			return "", false
		}
		return out, true
	}
	out := strings.concatenate({spec, old_base}, allocator)
	if _, ok := validate_name(out); !ok {
		delete(out, allocator)
		return "", false
	}
	return out, true
}
