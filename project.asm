

        cpu     186                     ; allows PUSH imm and immediate shifts
        org     100h                    ; .COM program entry point at offset 100h

; ============================================================================
; CONSTANTS (Appendix A)
; ============================================================================
SCREEN_W        equ 320
SCREEN_H        equ 200
TILE_SIZE       equ 16
MAP_COLS        equ 80                  ; extended 80-tile wide level (4 screens)
MAP_ROWS        equ 12
MAP_BYTES       equ 960                 ; 80 * 12 bytes
LEVEL_W         equ 1280                ; 80 * 16 pixels
LEVEL_H         equ 192                 ; 12 * 16 (bottom 8 rows stay black)
CAMERA_MAX      equ 960                 ; 1280 - 320

; Game States (Section 5.12)
STATE_TITLE     equ 0
STATE_PLAYING   equ 1
STATE_PAUSED    equ 2
STATE_DYING     equ 3
STATE_LIFE_LOST equ 4
STATE_WIN_SEQ   equ 5
STATE_LVL_COMP  equ 6
STATE_GAME_OVER equ 7
STATE_EXIT      equ 8

; Scan Codes (Appendix A.3)
KEY_ESC         equ 01h
KEY_ENTER       equ 1Ch
KEY_P           equ 19h
KEY_LSHIFT      equ 2Ah
KEY_SPACE       equ 39h
KEY_UP          equ 48h
KEY_LEFT        equ 4Bh
KEY_RIGHT       equ 4Dh
KEY_DOWN        equ 50h

; Enemy Types & States (Section 5.5)
ENEMY_NONE      equ 0
ENEMY_GOOMBA    equ 1
ENEMY_KOOPA     equ 2

ESTATE_INACTIVE equ 0                   ; waiting until within 1 tile of screen
ESTATE_WALK     equ 1                   ; normal walking
ESTATE_FLAT     equ 2                   ; stomped Goomba timer (30 frames)
ESTATE_SHELL    equ 3                   ; stationary Koopa shell
ESTATE_SLIDE    equ 4                   ; sliding Koopa shell

MAX_ENEMIES     equ 10                  ; max enemies in level table
ENEMY_REC_SIZE  equ 14                  ; bytes per enemy record


; ============================================================================
; SECTION 1: MAIN PROGRAM & STATE MACHINE (Modules 1, 14, 15)
; ============================================================================

main:
        call    ReserveFrameBuffer      ; allocate 64 KB off-screen segment
        jnc     memory_ok
        jmp     memory_error
memory_ok:
        mov     ax, 0013h               ; VGA Mode 13h (320x200, 256 colours)
        int     10h
        call    InitFont                ; copy 8x8 ROM font into font_data
        call    ConvertSprites          ; convert sprite letters to VGA indices
        call    BuildTileBitmaps        ; pre-render tiles 1..12
        call    InstallKeyboardHook     ; install custom INT 09h handler
        call    InstallTimerHook        ; install custom 30 Hz INT 08h handler

        mov     byte [game_state], STATE_TITLE
        mov     byte [selected], 0

state_machine_loop:
        mov     bl, [game_state]
        cmp     bl, STATE_EXIT
        je      quit_game
        xor     bh, bh
        shl     bx, 1
        call    word [state_jump_table + bx]
        jmp     state_machine_loop

quit_game:
        call    StopSound               ; ensure PC speaker is turned off
        call    RemoveTimerHook         ; restore BIOS timer rate & INT 08h vector
        call    RemoveKeyboardHook      ; restore BIOS INT 09h vector & buffer
        mov     ax, 0003h               ; return to 80x25 text mode
        int     10h
        mov     ax, 4C00h               ; terminate cleanly to DOS
        int     21h

memory_error:
        mov     dx, msg_no_memory
        mov     ah, 09h
        int     21h
        mov     ax, 4C01h
        int     21h


; ============================================================================
; SECTION 2: GRAPHICS BASICS (Module 2)
; ============================================================================

; Procedure: DrawRect
; Purpose: Draws a clipped solid rectangle into the frame buffer.
; Inputs: [bp+12]=x, [bp+10]=y, [bp+8]=w, [bp+6]=h, [bp+4]=colour
; Outputs: Rectangle rendered in frame buffer.
; Registers changed: None.
DrawRect:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es

        mov     si, [bp+12]             ; x
        mov     dx, [bp+10]             ; y
        mov     cx, [bp+8]              ; w
        mov     bx, [bp+6]              ; h

        test    si, si                  ; clip left
        jns     rect_left_ok
        add     cx, si
        xor     si, si
rect_left_ok:
        mov     ax, si                  ; clip right
        add     ax, cx
        cmp     ax, SCREEN_W
        jle     rect_right_ok
        mov     cx, SCREEN_W
        sub     cx, si
rect_right_ok:
        test    dx, dx                  ; clip top
        jns     rect_top_ok
        add     bx, dx
        xor     dx, dx
rect_top_ok:
        mov     ax, dx                  ; clip bottom
        add     ax, bx
        cmp     ax, SCREEN_H
        jle     rect_bottom_ok
        mov     bx, SCREEN_H
        sub     bx, dx
rect_bottom_ok:
        cmp     cx, 0
        jle     rect_done
        cmp     bx, 0
        jle     rect_done

        mov     di, dx
        shl     di, 8                   ; y * 256
        mov     ax, dx
        shl     ax, 6                   ; y * 64
        add     di, ax                  ; y * 320
        add     di, si                  ; + x
        mov     ax, [fb_seg]
        mov     es, ax
        mov     al, [bp+4]
        mov     ah, al
        cld
row_loop:
        push    cx
        push    di
        shr     cx, 1
        rep stosw
        jnc     row_even
        stosb
row_even:
        pop     di
        pop     cx
        add     di, SCREEN_W
        dec     bx
        jnz     row_loop
rect_done:
        pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     10


; Procedure: PutPixel
; Purpose: Draws a single clipped pixel into the frame buffer.
; Inputs: [bp+8]=x, [bp+6]=y, [bp+4]=colour
; Outputs: Pixel set in frame buffer if inside 320x200.
; Registers changed: None.
PutPixel:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    di
        push    es

        mov     ax, [bp+6]              ; y
        cmp     ax, SCREEN_H
        jae     pixel_done
        mov     bx, [bp+8]              ; x
        cmp     bx, SCREEN_W
        jae     pixel_done

        mov     di, ax
        shl     di, 8
        shl     ax, 6
        add     di, ax
        add     di, bx
        mov     ax, [fb_seg]
        mov     es, ax
        mov     al, [bp+4]
        mov     [es:di], al
pixel_done:
        pop     es
        pop     di
        pop     bx
        pop     ax
        pop     bp
        ret     6


; Procedure: DrawShapes
; Purpose: Draws a list of rectangles relative to (x, y).
; Inputs: [bp+8]=x, [bp+6]=y, [bp+4]=address of shape list
; Outputs: Shape rendered in frame buffer.
; Registers changed: None.
DrawShapes:
        push    bp
        mov     bp, sp
        push    ax
        push    cx
        push    si

        mov     si, [bp+4]
        mov     cx, [si]
        add     si, 2
        test    cx, cx
        jz      shapes_done
shape_loop:
        mov     ax, [si]
        add     ax, [bp+8]
        push    ax
        mov     ax, [si+2]
        add     ax, [bp+6]
        push    ax
        push    word [si+4]
        push    word [si+6]
        push    word [si+8]
        call    DrawRect
        add     si, 10
        loop    shape_loop
shapes_done:
        pop     si
        pop     cx
        pop     ax
        pop     bp
        ret     6


; Procedure: InitFont
; Purpose: Copies the 8x8 ROM BIOS font (128 chars) into font_data.
; Inputs: None.
; Outputs: font_data populated (1024 bytes).
; Registers changed: None.
InitFont:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    bp
        push    ds
        push    es

        mov     ax, 1130h
        mov     bh, 3
        int     10h
        push    es
        pop     ds
        mov     si, bp
        mov     ax, cs
        mov     es, ax
        mov     di, font_data
        mov     cx, 1024
        cld
        rep movsb

        pop     es
        pop     ds
        pop     bp
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: PrintText
; Purpose: Renders a null-terminated ASCII string on the 40x25 text grid.
; Inputs: [bp+10]=row, [bp+8]=col, [bp+6]=colour, [bp+4]=string ptr
; Outputs: Text drawn into frame buffer.
; Registers changed: None.
PrintText:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es

        mov     ax, [fb_seg]
        mov     es, ax
        mov     di, [bp+10]
        mov     ax, di
        shl     di, 11                  ; row * 2048
        shl     ax, 9                   ; row * 512
        add     di, ax                  ; row * 2560 (8 scanlines * 320)
        mov     ax, [bp+8]
        shl     ax, 3                   ; col * 8
        add     di, ax
        mov     si, [bp+4]
        mov     dl, [bp+6]
        cld
text_letter_loop:
        lodsb
        test    al, al
        jz      text_done
        push    si
        push    di
        xor     ah, ah
        shl     ax, 3
        add     ax, font_data
        mov     si, ax
        mov     cx, 8
glyph_row_loop:
        lodsb
        mov     ah, al
        xor     bx, bx
glyph_col_loop:
        shl     ah, 1
        jnc     glyph_next_col
        mov     [es:di+bx], dl
glyph_next_col:
        inc     bx
        cmp     bx, 8
        jb      glyph_col_loop
        add     di, SCREEN_W
        loop    glyph_row_loop
        pop     di
        add     di, 8
        pop     si
        jmp     text_letter_loop
text_done:
        pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     8


; ============================================================================
; SECTION 3: LEVEL MAP AND TILES (Module 3)
; ============================================================================

; Procedure: GetTile
; Purpose: Returns tile code at pixel coordinate (px, py) in working_map.
; Inputs: [bp+6]=px, [bp+4]=py
; Outputs: AX = tile code (0 if out of bounds).
; Registers changed: AX.
GetTile:
        push    bp
        mov     bp, sp
        push    bx
        push    cx
        push    dx

        mov     ax, [bp+4]              ; py
        cmp     ax, LEVEL_H             ; unsigned compare catches negative values
        jae     tile_outside
        mov     cx, [bp+6]              ; px
        cmp     cx, LEVEL_W
        jae     tile_outside

        shr     ax, 4                   ; row = py / 16
        mov     bx, MAP_COLS
        mul     bx                      ; AX = row * MAP_COLS
        shr     cx, 4                   ; col = px / 16
        add     ax, cx
        mov     bx, ax
        mov     al, [working_map + bx]
        xor     ah, ah
        jmp     tile_done
tile_outside:
        xor     ax, ax
tile_done:
        pop     dx
        pop     cx
        pop     bx
        pop     bp
        ret     4


; Procedure: SetTileAt
; Purpose: Sets tile code at (col, row) in working_map.
; Inputs: [bp+8]=col, [bp+6]=row, [bp+4]=new_code
; Outputs: working_map updated.
; Registers changed: None.
SetTileAt:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    dx

        mov     ax, [bp+6]              ; row
        cmp     ax, MAP_ROWS
        jae     set_tile_done
        mov     bx, [bp+8]              ; col
        cmp     bx, MAP_COLS
        jae     set_tile_done

        mov     dx, MAP_COLS
        mul     dx                      ; AX = row * MAP_COLS
        add     bx, ax
        mov     al, [bp+4]
        mov     [working_map + bx], al
set_tile_done:
        pop     dx
        pop     bx
        pop     ax
        pop     bp
        ret     6


; Procedure: DrawTile
; Purpose: Draws a 16x16 tile from its rectangle definition.
; Inputs: [bp+8]=x, [bp+6]=y, [bp+4]=tile_code
; Outputs: Tile drawn into frame buffer.
; Registers changed: None.
DrawTile:
        push    bp
        mov     bp, sp
        push    bx

        mov     bx, [bp+4]
        shl     bx, 1
        push    word [bp+8]
        push    word [bp+6]
        push    word [tile_shape_table + bx]
        call    DrawShapes

        pop     bx
        pop     bp
        ret     6


; Procedure: BuildTileBitmaps
; Purpose: Pre-renders tiles 1..12 over sky background into tile_bitmaps.
; Inputs: None.
; Outputs: tile_bitmaps populated.
; Registers changed: None.
BuildTileBitmaps:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    ds
        push    es

        mov     dx, 1
build_tile_loop:
        push    word 0
        push    word 0
        push    word 16
        push    word 16
        push    word [color_sky]
        call    DrawRect
        push    word 0
        push    word 0
        push    dx
        call    DrawTile

        mov     di, dx
        shl     di, 8
        add     di, tile_bitmaps
        mov     ax, [fb_seg]
        mov     ds, ax
        mov     ax, cs
        mov     es, ax
        xor     si, si
        mov     bx, 16
        cld
build_row_loop:
        mov     cx, 8
        rep movsw
        add     si, 304
        dec     bx
        jnz     build_row_loop
        mov     ax, cs
        mov     ds, ax
        inc     dx
        cmp     dx, 13
        jb      build_tile_loop

        pop     es
        pop     ds
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: BlitTile
; Purpose: Fast block-copies a cached 16x16 tile bitmap with horizontal clipping.
; Inputs: [bp+8]=tile_code, [bp+6]=screen_x, [bp+4]=screen_y
; Outputs: Tile blitted into frame buffer.
; Registers changed: None.
BlitTile:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es

        mov     bx, [bp+6]              ; screen_x
        mov     si, [bp+8]              ; tile_code
        shl     si, 8
        add     si, tile_bitmaps
        mov     cx, 16

        test    bx, bx
        jns     blit_left_ok
        sub     si, bx
        add     cx, bx
        xor     bx, bx
blit_left_ok:
        mov     ax, bx
        add     ax, cx
        cmp     ax, SCREEN_W
        jle     blit_right_ok
        mov     cx, SCREEN_W
        sub     cx, bx
blit_right_ok:
        cmp     cx, 0
        jle     blit_done

        mov     di, [bp+4]              ; screen_y
        mov     dx, di
        shl     di, 8
        shl     dx, 6
        add     di, dx
        add     di, bx
        mov     ax, [fb_seg]
        mov     es, ax
        mov     dx, 16
        cld
blit_row_loop:
        push    cx
        push    si
        push    di
        shr     cx, 1
        rep movsw
        jnc     blit_row_even
        movsb
blit_row_even:
        pop     di
        pop     si
        pop     cx
        add     si, 16
        add     di, SCREEN_W
        dec     dx
        jnz     blit_row_loop
blit_done:
        pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     6


; Procedure: DrawMap
; Purpose: Clears playfield rows 16..191 to sky and blits visible map tiles.
; Inputs: [bp+4]=camera_x
; Outputs: Visible level rendered into frame buffer.
; Registers changed: None.
DrawMap:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es

        mov     ax, [fb_seg]
        mov     es, ax
        mov     di, 5120                ; row 16 * 320
        mov     al, [color_sky]
        mov     ah, al
        mov     cx, 28160               ; 176 rows * 320 / 2 words
        cld
        rep stosw

        mov     si, [bp+4]
        shr     si, 4                   ; first column = camera_x / 16
        mov     dx, [bp+4]
        and     dx, 15                  ; sub-tile offset = camera_x mod 16
        xor     cx, cx
map_col_loop:
        mov     bx, si
        add     bx, cx
        cmp     bx, MAP_COLS
        jae     map_next_col
        add     bx, MAP_COLS            ; start at row 1
        mov     di, 1
map_row_loop:
        mov     al, [working_map + bx]
        test    al, al
        jz      map_next_row
        xor     ah, ah
        push    ax
        mov     ax, cx
        shl     ax, 4
        sub     ax, dx
        push    ax
        mov     ax, di
        shl     ax, 4
        push    ax
        call    BlitTile
map_next_row:
        add     bx, MAP_COLS
        inc     di
        cmp     di, MAP_ROWS
        jb      map_row_loop
map_next_col:
        inc     cx
        cmp     cx, 21
        jb      map_col_loop

        pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     2


; Procedure: ResetMap
; Purpose: Restores working_map from original_map using REP MOVSW.
; Inputs: None.
; Outputs: working_map reset.
; Registers changed: None.
ResetMap:
        push    ax
        push    cx
        push    si
        push    di
        push    es

        mov     ax, ds
        mov     es, ax
        mov     si, original_map
        mov     di, working_map
        mov     cx, MAP_BYTES / 2       ; 960 bytes = 480 words
        cld
        rep movsw

        pop     es
        pop     di
        pop     si
        pop     cx
        pop     ax
        ret


; ============================================================================
; SECTION 4: SPRITES (Module 4)
; ============================================================================

; Procedure: ConvertSprites
; Purpose: Converts ASCII colour codes in all 13 sprites to VGA palette indices.
; Inputs: None.
; Outputs: Sprite bitmaps contain palette indices (0 = transparent).
; Registers changed: None.
ConvertSprites:
        push    ax
        push    bx
        push    cx
        push    si
        push    di

        xor     di, di
convert_sprite_loop:
        mov     bx, di
        shl     bx, 1
        mov     si, [sprite_table + bx]
        mov     cl, [si]
        xor     ch, ch
        shl     cx, 4
        inc     si
convert_pixel_loop:
        mov     al, [si]
        cmp     al, '.'
        jne     convert_letter
        xor     al, al
        jmp     convert_store
convert_letter:
        xor     ah, ah
        push    ax
        call    GetSpriteColor
convert_store:
        mov     [si], al
        inc     si
        loop    convert_pixel_loop
        inc     di
        cmp     di, 13
        jb      convert_sprite_loop

        pop     di
        pop     si
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: GetSpriteColor
; Purpose: Looks up a sprite character in sprite_color_table.
; Inputs: [bp+4]=ASCII character
; Outputs: AX = VGA colour index.
; Registers changed: AX.
GetSpriteColor:
        push    bp
        mov     bp, sp
        push    bx

        mov     bx, sprite_color_table
        mov     ax, [bp+4]
search_letter:
        cmp     byte [bx], 0
        je      letter_unknown
        cmp     [bx], al
        je      letter_found
        add     bx, 2
        jmp     search_letter
letter_found:
        mov     al, [bx+1]
        xor     ah, ah
        jmp     letter_done
letter_unknown:
        xor     ax, ax
letter_done:
        pop     bx
        pop     bp
        ret     2


; Procedure: DrawSprite
; Purpose: Draws a 16-pixel-wide sprite with clipping, mirroring, and blink flags.
; Inputs: [bp+10]=screen_x, [bp+8]=screen_y, [bp+6]=sprite_ptr, [bp+4]=flags
;   flags bit 0: horizontal mirror; bit 1: half-transparent checkerboard.
; Outputs: Sprite drawn into frame buffer.
; Registers changed: None.
DrawSprite:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di

        cld
        mov     si, [bp+6]
        lodsb
        mov     bl, al
        mov     dx, [bp+8]
sprite_row_loop:
        xor     cx, cx
sprite_col_loop:
        lodsb
        test    al, al
        je      sprite_next_pixel

        mov     di, [bp+10]
        test    word [bp+4], 1
        jz      sprite_not_mirrored
        add     di, 15
        sub     di, cx
        jmp     sprite_have_x
sprite_not_mirrored:
        add     di, cx
sprite_have_x:
        test    word [bp+4], 2
        jz      sprite_plot
        push    ax
        mov     ax, di
        add     ax, dx
        test    al, 1
        pop     ax
        jnz     sprite_next_pixel
sprite_plot:
        xor     ah, ah
        push    di
        push    dx
        push    ax
        call    PutPixel
sprite_next_pixel:
        inc     cx
        cmp     cx, 16
        jb      sprite_col_loop
        inc     dx
        dec     bl
        jnz     sprite_row_loop

        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     8


; ============================================================================
; SECTION 5: FRAME BUFFER (Module 5)
; ============================================================================

; Procedure: ReserveFrameBuffer
; Purpose: Shrinks .COM memory block to 64 KB and allocates 64,000 bytes for fb_seg.
; Inputs: None.
; Outputs: CF=0 and fb_seg set on success; CF=1 on failure.
; Registers changed: Flags.
ReserveFrameBuffer:
        push    ax
        push    bx

        mov     ah, 4Ah
        mov     bx, 1000h
        int     21h
        jc      reserve_done

        mov     ah, 48h
        mov     bx, 0FA0h               ; 4000 paragraphs = 64,000 bytes
        int     21h
        jc      reserve_done
        mov     [fb_seg], ax
reserve_done:
        pop     bx
        pop     ax
        ret


; Procedure: ClearFrameBuffer
; Purpose: Fills the entire 64,000-byte frame buffer with a single colour.
; Inputs: [bp+4]=colour
; Outputs: Frame buffer cleared.
; Registers changed: None.
ClearFrameBuffer:
        push    bp
        mov     bp, sp
        push    ax
        push    cx
        push    di
        push    es

        mov     ax, [fb_seg]
        mov     es, ax
        xor     di, di
        mov     al, [bp+4]
        mov     ah, al
        mov     cx, 32000
        cld
        rep stosw

        pop     es
        pop     di
        pop     cx
        pop     ax
        pop     bp
        ret     2


; Procedure: PresentFrame
; Purpose: Waits for VGA vertical retrace and copies frame buffer to A000h.
; Inputs: None.
; Outputs: Tear-free frame displayed on screen.
; Registers changed: None.
PresentFrame:
        push    ax
        push    cx
        push    dx
        push    si
        push    di
        push    ds
        push    es

        ; Wait for vertical retrace start for tear-free presentation
        mov     dx, 03DAh
vsync_end:
        in      al, dx
        test    al, 08h
        jnz     vsync_end
vsync_start:
        in      al, dx
        test    al, 08h
        jz      vsync_start

        mov     ax, [fb_seg]
        mov     ds, ax
        mov     ax, 0A000h
        mov     es, ax
        xor     si, si
        xor     di, di
        mov     cx, 32000
        cld
        rep movsw

        pop     es
        pop     ds
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     ax
        ret


; ============================================================================
; SECTION 6: KEYBOARD INTERRUPT HANDLER (Module 7)
; ============================================================================

; Procedure: KeyboardISR
; Purpose: Handles INT 09h scan codes, tracking key_state and key_event tables.
; Inputs: Port 60h scan code.
; Outputs: key_state and key_event updated.
; Registers changed: None.
KeyboardISR:
        push    ax
        push    bx

        in      al, 60h
        cmp     al, 0E0h
        jne     key_not_prefix
        mov     byte [cs:key_after_prefix], 1
        jmp     key_send_eoi
key_not_prefix:
        mov     ah, [cs:key_after_prefix]
        mov     byte [cs:key_after_prefix], 0
        mov     bl, al
        and     bl, 7Fh
        cmp     ah, 1
        jne     key_real_code
        cmp     bl, 2Ah                 ; ignore fake Shift after E0h
        je      key_send_eoi
key_real_code:
        xor     bh, bh
        test    al, 80h
        jnz     key_released
        cmp     byte [cs:key_state + bx], 0
        jne     key_send_eoi
        mov     byte [cs:key_state + bx], 1
        mov     byte [cs:key_event + bx], 1
        jmp     key_send_eoi
key_released:
        mov     byte [cs:key_state + bx], 0
key_send_eoi:
        mov     al, 20h
        out     20h, al
        pop     bx
        pop     ax
        iret


; Procedure: InstallKeyboardHook
; Purpose: Saves original INT 09h vector and installs KeyboardISR.
; Inputs: None.
; Outputs: old_int09 saved.
; Registers changed: None.
InstallKeyboardHook:
        push    ax
        push    bx
        push    dx
        push    es

        mov     ax, 3509h
        int     21h
        mov     [old_int09], bx
        mov     [old_int09 + 2], es
        mov     dx, KeyboardISR
        mov     ax, 2509h
        int     21h

        pop     es
        pop     dx
        pop     bx
        pop     ax
        ret


; Procedure: RemoveKeyboardHook
; Purpose: Restores original INT 09h vector and clears BIOS keyboard buffer.
; Inputs: old_int09.
; Outputs: Original keyboard handler active.
; Registers changed: None.
RemoveKeyboardHook:
        push    ax
        push    dx
        push    ds
        push    es

        lds     dx, [old_int09]
        mov     ax, 2509h
        int     21h

        mov     ax, 0040h
        mov     es, ax
        mov     byte [es:0017h], 0
        mov     ax, [es:001Ch]
        mov     [es:001Ah], ax

        pop     es
        pop     ds
        pop     dx
        pop     ax
        ret


; Procedure: TryGetKey
; Purpose: Checks for any unread key press in key_event and consumes it.
; Inputs: None.
; Outputs: CF=1 and AL=scan code if pressed; CF=0 otherwise.
; Registers changed: AX, Flags.
TryGetKey:
        push    cx
        push    di
        push    es

        mov     ax, ds
        mov     es, ax
        mov     di, key_event
        mov     cx, 128
        xor     al, al
        cld
        repe scasb
        je      try_none
        dec     di
        mov     byte [di], 0
        mov     ax, di
        sub     ax, key_event
        stc
        jmp     try_done
try_none:
        clc
try_done:
        pop     es
        pop     di
        pop     cx
        ret


; Procedure: WasKeyPressed
; Purpose: Atomically tests and clears key_event for a specific scan code.
; Inputs: [bp+4]=scan_code
; Outputs: AL=1 if pressed since last check, 0 otherwise.
; Registers changed: AL.
WasKeyPressed:
        push    bp
        mov     bp, sp
        push    bx

        mov     bx, [bp+4]
        and     bx, 7Fh
        xor     al, al
        xchg    al, [key_event + bx]

        pop     bx
        pop     bp
        ret     2


; Procedure: ClearKeyEvents
; Purpose: Clears all pending key_event flags.
; Inputs: None.
; Outputs: key_event zeroed.
; Registers changed: None.
ClearKeyEvents:
        push    ax
        push    cx
        push    di
        push    es

        mov     ax, ds
        mov     es, ax
        mov     di, key_event
        mov     cx, 64
        xor     ax, ax
        cld
        rep stosw

        pop     es
        pop     di
        pop     cx
        pop     ax
        ret


; Procedure: WaitForKey
; Purpose: Waits on timer ticks until a key is pressed.
; Inputs: None.
; Outputs: AL = scan code.
; Registers changed: AX, Flags.
WaitForKey:
wait_key_loop:
        call    WaitForTick
        call    TryGetKey
        jnc     wait_key_loop
        ret


; ============================================================================
; SECTION 7: TIMER, GAME CLOCK & PC SPEAKER SOUND (Module 8 + Bonus)
; ============================================================================

; Procedure: TimerISR
; Purpose: Increments tick_count at 30 Hz, steps sound sequencer, chains BIOS INT 08h.
; Inputs: None.
; Outputs: tick_count incremented, PC speaker updated.
; Registers changed: None.
TimerISR:
        push    ax
        inc     word [cs:tick_count]
        call    UpdateSound
        mov     ax, [cs:bios_acc]
        add     ax, [cs:timer_divisor]
        mov     [cs:bios_acc], ax
        jc      timer_call_bios
        mov     al, 20h
        out     20h, al
        pop     ax
        iret
timer_call_bios:
        pop     ax
        jmp     far [cs:old_int08]


; Procedure: PlaySound
; Purpose: Starts a non-blocking PC speaker sound effect sequence.
; Inputs: [bp+4]=address of sound sequence (dw divisor, db ticks; terminated by 0)
; Outputs: sound_ptr set and first tone started immediately.
; Registers changed: None.
PlaySound:
        push    bp
        mov     bp, sp
        push    ax
        push    si

        cli
        mov     si, [bp+4]
        mov     ax, [si]
        test    ax, ax
        jz      play_snd_done
        mov     [sound_ptr], si
        mov     byte [sound_timer], 0
        call    UpdateSound
play_snd_done:
        sti

        pop     si
        pop     ax
        pop     bp
        ret     2


; Procedure: UpdateSound
; Purpose: Advances active PC speaker frequency table on each 30 Hz timer tick.
; Inputs: CS:sound_ptr, CS:sound_timer.
; Outputs: PIT channel 2 & speaker gate port 61h updated.
; Registers changed: None.
UpdateSound:
        push    ax
        push    si

        mov     si, [cs:sound_ptr]
        test    si, si
        jz      upd_snd_done

        cmp     byte [cs:sound_timer], 0
        je      upd_snd_next
        dec     byte [cs:sound_timer]
        jnz     upd_snd_done

upd_snd_next:
        mov     ax, [cs:si]
        test    ax, ax
        jz      upd_snd_stop

        ; Program PIT Channel 2 (square wave, mode 3)
        push    ax
        mov     al, 0B6h
        out     43h, al
        pop     ax
        out     42h, al
        mov     al, ah
        out     42h, al

        ; Enable PC speaker output (bits 0 and 1 of port 61h)
        in      al, 61h
        or      al, 03h
        out     61h, al

        mov     al, [cs:si+2]
        mov     [cs:sound_timer], al
        add     word [cs:sound_ptr], 3
        jmp     upd_snd_done

upd_snd_stop:
        mov     word [cs:sound_ptr], 0
        mov     byte [cs:sound_timer], 0
        in      al, 61h
        and     al, 0FCh
        out     61h, al

upd_snd_done:
        pop     si
        pop     ax
        ret


; Procedure: StopSound
; Purpose: Immediately stops any playing PC speaker sound effect.
; Inputs: None.
; Outputs: PC speaker turned off, sound_ptr cleared.
; Registers changed: None.
StopSound:
        push    ax

        cli
        mov     word [sound_ptr], 0
        mov     byte [sound_timer], 0
        in      al, 61h
        and     al, 0FCh
        out     61h, al
        sti

        pop     ax
        ret


; Procedure: InstallTimerHook
; Purpose: Installs TimerISR and sets PIT channel 0 divisor to 39772 (30 Hz).
; Inputs: None.
; Outputs: old_int08 saved, timer running at 30 Hz.
; Registers changed: None.
InstallTimerHook:
        push    ax
        push    bx
        push    dx
        push    es

        mov     ax, 3508h
        int     21h
        mov     [old_int08], bx
        mov     [old_int08 + 2], es
        mov     dx, TimerISR
        mov     ax, 2508h
        int     21h

        cli
        mov     al, 36h
        out     43h, al
        mov     ax, [timer_divisor]
        out     40h, al
        mov     al, ah
        out     40h, al
        sti

        pop     es
        pop     dx
        pop     bx
        pop     ax
        ret


; Procedure: RemoveTimerHook
; Purpose: Restores PIT channel 0 to 18.2 Hz and restores BIOS INT 08h vector.
; Inputs: old_int08.
; Outputs: Original system timer restored.
; Registers changed: None.
RemoveTimerHook:
        push    ax
        push    dx
        push    ds

        cli
        mov     al, 36h
        out     43h, al
        xor     al, al
        out     40h, al
        out     40h, al
        sti

        lds     dx, [old_int08]
        mov     ax, 2508h
        int     21h

        pop     ds
        pop     dx
        pop     ax
        ret


; Procedure: WaitForTick
; Purpose: Halts CPU until tick_count advances by at least 1 tick.
; Inputs: None.
; Outputs: last_tick updated.
; Registers changed: None.
WaitForTick:
        push    ax
wait_tick_loop:
        mov     ax, [tick_count]
        cmp     ax, [last_tick]
        jne     tick_arrived
        hlt
        jmp     wait_tick_loop
tick_arrived:
        mov     [last_tick], ax
        pop     ax
        ret


; Procedure: ResetClock
; Purpose: Resets level countdown clock to 300 seconds.
; Inputs: None.
; Outputs: game_time=300, clock_base=tick_count.
; Registers changed: None.
ResetClock:
        push    ax
        mov     word [game_time], 300
        mov     ax, [tick_count]
        mov     [clock_base], ax
        pop     ax
        ret


; Procedure: UpdateGameClock
; Purpose: Decrements game_time once every 30 timer ticks (1 second).
; Inputs: None.
; Outputs: CF=1 if game_time changed, CF=0 otherwise.
; Registers changed: Flags.
UpdateGameClock:
        push    ax
        push    bx

        xor     bx, bx
clock_check:
        mov     ax, [tick_count]
        sub     ax, [clock_base]
        cmp     ax, 30
        jb      clock_done
        add     word [clock_base], 30
        cmp     word [game_time], 0
        je      clock_check
        dec     word [game_time]
        mov     bx, 1
        jmp     clock_check
clock_done:
        clc
        test    bx, bx
        jz      clock_exit
        stc
clock_exit:
        pop     bx
        pop     ax
        ret


; ============================================================================
; SECTION 8: PLAYER MOVEMENT AND PHYSICS (Module 9)
; ============================================================================

; Procedure: MoveToward
; Purpose: Moves signed value toward target by at most step without overshooting.
; Inputs: [bp+8]=current, [bp+6]=target, [bp+4]=step
; Outputs: AX = updated signed value.
; Registers changed: AX.
MoveToward:
        push    bp
        mov     bp, sp
        push    bx

        mov     ax, [bp+8]
        mov     bx, [bp+6]
        cmp     ax, bx
        je      toward_done
        jl      toward_below
        sub     ax, [bp+4]
        cmp     ax, bx
        jge     toward_done
        mov     ax, bx
        jmp     toward_done
toward_below:
        add     ax, [bp+4]
        cmp     ax, bx
        jle     toward_done
        mov     ax, bx
toward_done:
        pop     bx
        pop     bp
        ret     6


; Procedure: AddVelocity
; Purpose: Adds an 8.8 signed velocity to a 16.8 position (whole word + frac byte).
; Inputs: [bp+8]=ptr_whole, [bp+6]=ptr_frac, [bp+4]=vel_8_8
; Outputs: Position updated in memory.
; Registers changed: None.
AddVelocity:
        push    bp
        mov     bp, sp
        push    ax
        push    si
        push    di

        mov     ax, [bp+4]
        mov     si, [bp+6]
        mov     di, [bp+8]
        add     [si], al
        mov     al, ah
        cbw
        adc     [di], ax

        pop     di
        pop     si
        pop     ax
        pop     bp
        ret     6


; Procedure: ResetHero
; Purpose: Places Mario at start (x=32, feet y=160) as Small Mario (HP=1).
; Inputs: None.
; Outputs: Hero state variables initialized.
; Registers changed: None.
ResetHero:
        mov     word [hero_x], 32
        mov     byte [hero_x_frac], 0
        mov     word [hero_y], 160
        mov     byte [hero_y_frac], 0
        mov     word [hero_vx], 0
        mov     word [hero_vy], 0
        mov     byte [hero_on_ground], 1
        mov     byte [hero_facing], 1
        mov     byte [hero_form], 0
        mov     word [hero_hp], 1
        mov     word [hero_invuln], 0
        mov     byte [hero_stomp_chain], 0
        mov     word [hero_prev_y], 160
        mov     byte [hero_pit], 0
        mov     byte [hero_touch_flag], 0
        mov     byte [hero_flag_row], 0
        mov     byte [head_hit], 0
        ret


; Procedure: UpdateHero
; Purpose: Updates Mario's velocity, jump, position, and tile collisions.
; Inputs: key_state, hero variables.
; Outputs: Updated hero position, velocity, and collision flags.
; Registers changed: None.
UpdateHero:
        push    ax
        push    bx
        push    dx

        ; 1. Horizontal acceleration / friction / braking
        mov     ax, [max_walk_speed]
        cmp     byte [key_state + KEY_LSHIFT], 0
        je      limit_chosen
        mov     ax, [max_run_speed]
limit_chosen:
        mov     bl, [key_state + KEY_RIGHT]
        mov     bh, [key_state + KEY_LEFT]
        cmp     bl, bh
        je      no_direction
        test    bl, bl
        jz      go_left

        mov     byte [hero_facing], 1
        mov     bx, ax
        mov     ax, [hero_vx]
        mov     dx, [walk_accel]
        cmp     ax, 0
        jge     right_not_braking
        mov     dx, [brake_decel]
        jmp     speed_ready
right_not_braking:
        cmp     ax, bx
        jle     speed_ready
        mov     dx, [friction]
        jmp     speed_ready

go_left:
        mov     byte [hero_facing], 0
        neg     ax
        mov     bx, ax
        mov     ax, [hero_vx]
        mov     dx, [walk_accel]
        cmp     ax, 0
        jle     left_not_braking
        mov     dx, [brake_decel]
        jmp     speed_ready
left_not_braking:
        cmp     ax, bx
        jge     speed_ready
        mov     dx, [friction]
        jmp     speed_ready

no_direction:
        xor     bx, bx
        mov     ax, [hero_vx]
        mov     dx, [friction]
speed_ready:
        push    ax
        push    bx
        push    dx
        call    MoveToward
        mov     [hero_vx], ax

        ; 2. Gravity
        mov     ax, [hero_vy]
        add     ax, [gravity]
        cmp     ax, [max_fall_speed]
        jle     gravity_done
        mov     ax, [max_fall_speed]
gravity_done:
        mov     [hero_vy], ax

        ; 3. Jump & variable jump height cut-off
        push    word KEY_SPACE
        call    WasKeyPressed
        test    al, al
        jz      jump_checked
        cmp     byte [hero_on_ground], 0
        je      jump_checked
        mov     ax, [jump_start_speed]
        mov     [hero_vy], ax
        mov     byte [hero_on_ground], 0
        push    word snd_jump
        call    PlaySound
jump_checked:
        mov     ax, [hero_vy]
        cmp     ax, 0
        jge     cut_checked
        cmp     byte [key_state + KEY_SPACE], 0
        jne     cut_checked
        cmp     ax, [jump_cutoff_speed]
        jge     cut_checked
        mov     ax, [jump_cutoff_speed]
        mov     [hero_vy], ax
cut_checked:

        ; 4. Axis-separated movement & world collision
        mov     ax, [hero_y]
        mov     [hero_prev_y], ax

        push    word hero_x
        push    word hero_x_frac
        push    word [hero_vx]
        call    AddVelocity

        mov     ax, [hero_x]
        cmp     ax, [hero_min_x]
        jge     x_min_ok
        mov     ax, [hero_min_x]
        mov     [hero_x], ax
        mov     byte [hero_x_frac], 0
        mov     word [hero_vx], 0
        jmp     x_checked
x_min_ok:
        cmp     ax, [hero_max_x]
        jle     x_checked
        mov     ax, [hero_max_x]
        mov     [hero_x], ax
        mov     byte [hero_x_frac], 0
        mov     word [hero_vx], 0
x_checked:
        call    ResolveHorizontal

        push    word hero_y
        push    word hero_y_frac
        push    word [hero_vy]
        call    AddVelocity
        call    ResolveVertical
        call    CheckHeroPit
        call    CheckFlagPole

        pop     dx
        pop     bx
        pop     ax
        ret


; Procedure: DrawHero
; Purpose: Draws Mario (Small/Super, animated run/stand/jump, mirrored/blinking).
; Inputs: hero variables, tick_count, camera_x.
; Outputs: Mario sprite drawn into frame buffer.
; Registers changed: None.
DrawHero:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si

        xor     bx, bx                  ; pose 0 = stand
        cmp     byte [hero_on_ground], 0
        jne     pose_on_ground
        mov     bx, 3                   ; pose 3 = jump
        jmp     pose_chosen
pose_on_ground:
        cmp     word [hero_vx], 0
        je      pose_chosen
        mov     bx, 1                   ; pose 1 = run frame A
        test    word [tick_count], 4    ; alternate run frames every 4 ticks
        jz      pose_chosen
        mov     bx, 2                   ; pose 2 = run frame B
pose_chosen:
        cmp     byte [hero_form], 0
        je      form_small
        add     bx, 4                   ; Super Mario sprites
form_small:
        shl     bx, 1
        mov     si, [hero_sprite_table + bx]
        mov     al, [si]
        xor     ah, ah
        mov     dx, [hero_y]
        sub     dx, ax                  ; top = feet - height
        xor     cx, cx
        cmp     byte [hero_facing], 0
        jne     draw_not_mirrored
        or      cx, 1                   ; mirror flag
draw_not_mirrored:
        cmp     word [hero_invuln], 0
        je      draw_no_blink
        test    word [hero_invuln], 2   ; blink every 2 frames while invulnerable
        jz      draw_no_blink
        or      cx, 2                   ; half-transparent blink flag
draw_no_blink:
        mov     ax, [hero_x]
        sub     ax, [camera_x]
        push    ax
        push    dx
        push    si
        push    cx
        call    DrawSprite

        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; ============================================================================
; SECTION 9: COLLISION DETECTION (Module 10)
; ============================================================================

; Procedure: GetHeroHeight
; Purpose: Returns Mario's hitbox height (16 for Small, 32 for Super).
; Inputs: hero_form.
; Outputs: AX = height.
; Registers changed: AX.
GetHeroHeight:
        mov     ax, 16
        cmp     byte [hero_form], 0
        je      height_done
        mov     ax, 32
height_done:
        ret


; Procedure: IsSolidAt
; Purpose: Checks if tile at world (px, py) is solid.
; Inputs: [bp+6]=px, [bp+4]=py
; Outputs: AX = 1 if solid, 0 otherwise.
; Registers changed: AX.
IsSolidAt:
        push    bp
        mov     bp, sp
        push    bx

        push    word [bp+6]
        push    word [bp+4]
        call    GetTile
        mov     bx, ax
        mov     al, [tile_solid_table + bx]
        xor     ah, ah

        pop     bx
        pop     bp
        ret     4


; Procedure: ColumnHasTile
; Purpose: Scans vertical line (x, y_top..y_bot) for solid tiles (kind=1) or flag (kind=2).
; Inputs: [bp+10]=x, [bp+8]=y_top, [bp+6]=y_bot, [bp+4]=kind
; Outputs: AX = 1 if matched, 0 otherwise.
; Registers changed: AX.
ColumnHasTile:
        push    bp
        mov     bp, sp
        push    dx

        mov     dx, [bp+8]
column_point_loop:
        push    word [bp+10]
        push    dx
        cmp     word [bp+4], 1
        jne     column_flag_kind
        call    IsSolidAt
        jmp     column_tested
column_flag_kind:
        call    GetTile
        cmp     ax, 12
        mov     ax, 0
        jne     column_tested
        mov     ax, 1
column_tested:
        test    ax, ax
        jnz     column_done
        cmp     dx, [bp+6]
        jge     column_done
        add     dx, 16
        cmp     dx, [bp+6]
        jle     column_point_loop
        mov     dx, [bp+6]
        jmp     column_point_loop
column_done:
        pop     dx
        pop     bp
        ret     8


; Procedure: ResolveHorizontal
; Purpose: Resolves horizontal wall collisions for Mario's 12px wide hitbox.
; Inputs: hero variables.
; Outputs: hero_x, hero_x_frac, hero_vx adjusted if hitting a wall.
; Registers changed: None.
ResolveHorizontal:
        push    ax
        push    bx
        push    cx
        push    dx

        cmp     word [hero_vx], 0
        je      horizontal_done
        call    GetHeroHeight
        mov     cx, [hero_y]
        sub     cx, ax                  ; top of hitbox
        mov     dx, [hero_y]
        dec     dx                      ; bottom pixel of hitbox
        cmp     word [hero_vx], 0
        jl      horizontal_left

        mov     bx, [hero_x]
        add     bx, 13                  ; right edge of hitbox (x + 2 + 12 - 1)
        push    bx
        push    cx
        push    dx
        push    word 1
        call    ColumnHasTile
        test    ax, ax
        jz      horizontal_done
        shr     bx, 4
        shl     bx, 4
        sub     bx, 14
        mov     [hero_x], bx
        jmp     horizontal_stop

horizontal_left:
        mov     bx, [hero_x]
        add     bx, 2                   ; left edge of hitbox
        push    bx
        push    cx
        push    dx
        push    word 1
        call    ColumnHasTile
        test    ax, ax
        jz      horizontal_done
        shr     bx, 4
        inc     bx
        shl     bx, 4
        sub     bx, 2
        mov     [hero_x], bx
horizontal_stop:
        mov     byte [hero_x_frac], 0
        mov     word [hero_vx], 0
horizontal_done:
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: ResolveVertical
; Purpose: Resolves floor landing and ceiling head-hits for Mario.
; Inputs: hero variables.
; Outputs: hero_y, hero_vy, hero_on_ground, head_hit updated.
; Registers changed: None.
ResolveVertical:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si

        call    GetHeroHeight
        mov     cx, ax
        mov     bx, [hero_x]
        add     bx, 2                   ; left edge of hitbox
        mov     dx, [hero_x]
        add     dx, 13                  ; right edge of hitbox
        cmp     word [hero_vy], 0
        jl      vertical_rising

        ; Falling or standing: test row directly under feet
        push    bx
        push    word [hero_y]
        call    IsSolidAt
        test    ax, ax
        jnz     vertical_land
        push    dx
        push    word [hero_y]
        call    IsSolidAt
        test    ax, ax
        jnz     vertical_land
        mov     byte [hero_on_ground], 0
        jmp     vertical_done
vertical_land:
        mov     ax, [hero_y]
        shr     ax, 4
        shl     ax, 4
        mov     [hero_y], ax
        mov     byte [hero_y_frac], 0
        mov     word [hero_vy], 0
        mov     byte [hero_on_ground], 1
        mov     byte [hero_stomp_chain], 0
        jmp     vertical_done

vertical_rising:
        mov     si, [hero_y]
        sub     si, cx                  ; top row of hitbox
        push    bx
        push    si
        call    IsSolidAt
        test    ax, ax
        jnz     vertical_head
        push    dx
        push    si
        call    IsSolidAt
        test    ax, ax
        jnz     vertical_head
        mov     byte [hero_on_ground], 0
        jmp     vertical_done
vertical_head:
        mov     ax, si
        shr     ax, 4
        inc     ax
        shl     ax, 4
        add     ax, cx
        mov     [hero_y], ax
        mov     byte [hero_y_frac], 0
        mov     word [hero_vy], 0
        mov     byte [hero_on_ground], 0

        ; Trigger tile under horizontal centre of Mario's head (Section 5.9)
        mov     ax, [hero_x]
        add     ax, 8
        shr     ax, 4
        mov     [head_hit_col], ax
        mov     ax, si
        shr     ax, 4
        mov     [head_hit_row], ax
        mov     byte [head_hit], 1
vertical_done:
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: CheckHeroPit
; Purpose: Sets hero_pit=1 if Mario's top edge falls below y=192.
; Inputs: hero_y, hero_form.
; Outputs: hero_pit.
; Registers changed: None.
CheckHeroPit:
        push    ax

        call    GetHeroHeight
        neg     ax
        add     ax, [hero_y]
        cmp     ax, LEVEL_H
        jl      pit_done
        mov     byte [hero_pit], 1
pit_done:
        pop     ax
        ret


; Procedure: CheckFlagPole
; Purpose: Sets hero_touch_flag=1 and records hero_flag_row on contact with tile 12.
; Inputs: hero variables.
; Outputs: hero_touch_flag, hero_flag_row.
; Registers changed: None.
CheckFlagPole:
        push    ax
        push    bx
        push    cx
        push    dx

        cmp     byte [hero_touch_flag], 0
        jne     flag_done
        call    GetHeroHeight
        mov     cx, [hero_y]
        sub     cx, ax
        mov     dx, [hero_y]
        dec     dx
        mov     bx, [hero_x]
        add     bx, 2
        push    bx
        push    cx
        push    dx
        push    word 2
        call    ColumnHasTile
        test    ax, ax
        jnz     flag_touched
        mov     bx, [hero_x]
        add     bx, 13
        push    bx
        push    cx
        push    dx
        push    word 2
        call    ColumnHasTile
        test    ax, ax
        jz      flag_done
flag_touched:
        mov     byte [hero_touch_flag], 1
        mov     ax, dx
        shr     ax, 4
        mov     [hero_flag_row], al
flag_done:
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: RectsOverlap
; Purpose: Signed AABB overlap check between two rectangles.
; Inputs: [bp+18]=x1, [bp+16]=y1, [bp+14]=w1, [bp+12]=h1,
;         [bp+10]=x2, [bp+8]=y2,  [bp+6]=w2,  [bp+4]=h2
; Outputs: AX = 1 if overlapping, 0 otherwise.
; Registers changed: AX.
RectsOverlap:
        push    bp
        mov     bp, sp

        mov     ax, [bp+10]
        add     ax, [bp+6]
        cmp     [bp+18], ax
        jge     overlap_no
        mov     ax, [bp+18]
        add     ax, [bp+14]
        cmp     [bp+10], ax
        jge     overlap_no
        mov     ax, [bp+8]
        add     ax, [bp+4]
        cmp     [bp+16], ax
        jge     overlap_no
        mov     ax, [bp+16]
        add     ax, [bp+12]
        cmp     [bp+8], ax
        jge     overlap_no
        mov     ax, 1
        jmp     overlap_done
overlap_no:
        xor     ax, ax
overlap_done:
        pop     bp
        ret     16


; Procedure: StompOrHurt
; Purpose: Evaluates Mario vs enemy box collision (Section 5.6).
; Inputs: [bp+10]=ex, [bp+8]=ey, [bp+6]=ew, [bp+4]=eh
; Outputs: AX = 0 (none), 1 (stomp), 2 (hurt).
; Registers changed: AX.
StompOrHurt:
        push    bp
        mov     bp, sp
        push    bx
        push    cx

        call    GetHeroHeight
        mov     bx, [hero_y]
        sub     bx, ax
        mov     cx, [hero_x]
        add     cx, 2
        push    cx
        push    bx
        push    word 12
        push    ax
        push    word [bp+10]
        push    word [bp+8]
        push    word [bp+6]
        push    word [bp+4]
        call    RectsOverlap
        test    ax, ax
        jz      stomp_none

        ; Stomp check: moving down AND prev feet above upper half of enemy
        cmp     word [hero_vy], 0
        jle     stomp_hurt
        mov     ax, [bp+4]
        shr     ax, 1
        add     ax, [bp+8]
        cmp     [hero_prev_y], ax
        jg      stomp_hurt
        mov     ax, 1
        jmp     stomp_done
stomp_hurt:
        cmp     word [hero_invuln], 0
        jne     stomp_none
        mov     ax, 2
        jmp     stomp_done
stomp_none:
        xor     ax, ax
stomp_done:
        pop     cx
        pop     bx
        pop     bp
        ret     8


; ============================================================================
; SECTION 10: CAMERA AND SCROLLING (Module 6)
; ============================================================================

; Procedure: UpdateCamera
; Purpose: Advances one-way camera when Mario passes screen x=160 and enforces left wall.
; Inputs: hero_x, camera_x.
; Outputs: camera_x, hero_x, hero_vx updated.
; Registers changed: None.
UpdateCamera:
        push    ax

        mov     ax, [hero_x]
        sub     ax, [camera_x]
        cmp     ax, 160
        jle     camera_checked
        mov     ax, [hero_x]
        sub     ax, 160
        cmp     ax, CAMERA_MAX
        jle     camera_not_too_far
        mov     ax, CAMERA_MAX
camera_not_too_far:
        cmp     ax, [camera_x]
        jle     camera_checked
        mov     [camera_x], ax
camera_checked:
        mov     ax, [hero_x]
        cmp     ax, [camera_x]
        jge     camera_wall_ok
        mov     ax, [camera_x]
        mov     [hero_x], ax
        mov     byte [hero_x_frac], 0
        mov     word [hero_vx], 0
camera_wall_ok:
        pop     ax
        ret


; ============================================================================
; SECTION 11: ENEMIES & SHELLS (Module 11)
; ============================================================================
; Enemy record layout (14 bytes each):
;   +0  db type       (0=none, 1=Goomba, 2=Koopa)
;   +1  db state      (0=inactive, 1=walk, 2=flat, 3=shell, 4=slide)
;   +2  dw x          (world x top-left)
;   +4  db x_frac
;   +5  dw y          (world y top-left)
;   +7  db y_frac
;   +8  dw vx         (8.8 signed speed)
;   +10 dw vy         (8.8 signed vertical speed)
;   +12 db dir        (0=left, 1=right)
;   +13 db timer      (flat Goomba countdown or shell kick grace frames)

; Procedure: ResetEnemies
; Purpose: Copies enemy_init_table into enemy_table at level start / after death.
; Inputs: None.
; Outputs: enemy_table initialized.
; Registers changed: None.
ResetEnemies:
        push    ax
        push    cx
        push    si
        push    di
        push    es

        mov     ax, ds
        mov     es, ax
        mov     si, enemy_init_table
        mov     di, enemy_table
        mov     cx, (MAX_ENEMIES * ENEMY_REC_SIZE) / 2
        cld
        rep movsw

        pop     es
        pop     di
        pop     si
        pop     cx
        pop     ax
        ret


; Procedure: UpdateEnemies
; Purpose: Updates activation, movement, edge/wall turning, gravity, and shell collisions.
; Inputs: enemy_table, camera_x, working_map.
; Outputs: Updated enemy states and positions.
; Registers changed: None.
UpdateEnemies:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di

        mov     si, enemy_table
        xor     cx, cx                  ; enemy index 0..9
enemy_loop:
        cmp     byte [si], ENEMY_NONE
        jne     enemy_active_slot
        jmp     enemy_next
enemy_active_slot:

        ; Decrement timer if active (flat Goomba or shell grace)
        cmp     byte [si+13], 0
        je      enemy_no_timer
        dec     byte [si+13]
        cmp     byte [si+1], ESTATE_FLAT
        jne     enemy_no_timer
        cmp     byte [si+13], 0
        jne     enemy_no_timer
        mov     byte [si], ENEMY_NONE   ; flat Goomba vanishes after 1 second
        jmp     enemy_next
enemy_no_timer:

        ; Despawn if fallen into a pit or >32px left of camera (Section 5.3, 5.5)
        mov     ax, [si+5]
        cmp     ax, LEVEL_H
        jl      enemy_not_pit
        mov     byte [si], ENEMY_NONE
        jmp     enemy_next
enemy_not_pit:
        mov     ax, [camera_x]
        sub     ax, 32
        cmp     [si+2], ax
        jge     enemy_not_left_despawn
        mov     byte [si], ENEMY_NONE
        jmp     enemy_next
enemy_not_left_despawn:

        ; Activation check: starts walking when within 1 tile (16px) of screen right
        cmp     byte [si+1], ESTATE_INACTIVE
        jne     enemy_already_active
        mov     ax, [camera_x]
        add     ax, SCREEN_W + 16
        cmp     [si+2], ax
        jle     enemy_activate_now
        jmp     enemy_next
enemy_activate_now:
        mov     byte [si+1], ESTATE_WALK
        mov     byte [si+12], 0         ; start walking left toward Mario

enemy_already_active:
        ; Flat Goombas do not move
        cmp     byte [si+1], ESTATE_FLAT
        jne     enemy_can_move
        jmp     enemy_next
enemy_can_move:

        ; Set horizontal speed from state and direction
        cmp     byte [si+1], ESTATE_SHELL
        jne     enemy_not_stationary_shell
        mov     word [si+8], 0
        jmp     enemy_apply_gravity
enemy_not_stationary_shell:
        cmp     byte [si+1], ESTATE_SLIDE
        jne     enemy_walk_speed
        mov     ax, [shell_slide_speed]
        cmp     byte [si+12], 0
        jne     enemy_set_vx
        neg     ax
        jmp     enemy_set_vx
enemy_walk_speed:
        mov     ax, [goomba_speed]
        cmp     byte [si], ENEMY_GOOMBA
        je      enemy_dir_sign
        mov     ax, [koopa_speed]
enemy_dir_sign:
        cmp     byte [si+12], 0
        jne     enemy_set_vx
        neg     ax
enemy_set_vx:
        mov     [si+8], ax

enemy_apply_gravity:
        mov     ax, [si+10]
        add     ax, [gravity]
        cmp     ax, [max_fall_speed]
        jle     enemy_grav_ok
        mov     ax, [max_fall_speed]
enemy_grav_ok:
        mov     [si+10], ax

        ; Move horizontally
        lea     ax, [si+2]
        push    ax
        lea     ax, [si+4]
        push    ax
        push    word [si+8]
        call    AddVelocity

        ; Horizontal wall collision
        mov     ax, [si+8]
        cmp     ax, 0
        je      enemy_horiz_done
        jl      enemy_check_left_wall

        ; Moving right: check x + 15 at y + 4 and y + 12
        mov     bx, [si+2]
        add     bx, 15
        mov     dx, [si+5]
        add     dx, 4
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jnz     enemy_hit_right_wall
        mov     dx, [si+5]
        add     dx, 12
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jz      enemy_horiz_done
enemy_hit_right_wall:
        shr     bx, 4
        shl     bx, 4
        sub     bx, 16
        mov     [si+2], bx
        mov     byte [si+4], 0
        mov     byte [si+12], 0         ; turn left
        jmp     enemy_horiz_done

enemy_check_left_wall:
        mov     bx, [si+2]
        mov     dx, [si+5]
        add     dx, 4
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jnz     enemy_hit_left_wall
        mov     dx, [si+5]
        add     dx, 12
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jz      enemy_horiz_done
enemy_hit_left_wall:
        shr     bx, 4
        inc     bx
        shl     bx, 4
        mov     [si+2], bx
        mov     byte [si+4], 0
        mov     byte [si+12], 1         ; turn right

enemy_horiz_done:
        ; Move vertically
        lea     ax, [si+5]
        push    ax
        lea     ax, [si+7]
        push    ax
        push    word [si+10]
        call    AddVelocity

        ; Vertical floor check at y + 16 (left x+2 and right x+13)
        mov     dx, [si+5]
        add     dx, 16
        mov     bx, [si+2]
        add     bx, 2
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jnz     enemy_landed
        mov     bx, [si+2]
        add     bx, 13
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jz      enemy_in_air

enemy_landed:
        mov     ax, [si+5]
        add     ax, 16
        shr     ax, 4
        shl     ax, 4
        sub     ax, 16
        mov     [si+5], ax
        mov     byte [si+7], 0
        mov     word [si+10], 0

        ; Koopa turns around at platform ledges (Section 5.5)
        cmp     byte [si], ENEMY_KOOPA
        jne     enemy_in_air
        cmp     byte [si+1], ESTATE_WALK
        jne     enemy_in_air
        mov     bx, [si+2]
        cmp     byte [si+12], 0
        je      koopa_check_left_edge
        add     bx, 15
koopa_check_left_edge:
        mov     dx, [si+5]
        add     dx, 17                  ; 1 pixel below feet at leading edge
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jnz     enemy_in_air
        xor     byte [si+12], 1         ; reverse direction at ledge

enemy_in_air:
        ; Enemy-vs-enemy & sliding shell kills (Section 5.5)
        mov     di, enemy_table
        xor     dx, dx
enemy_pair_loop:
        cmp     dx, cx
        je      enemy_pair_next
        cmp     byte [di], ENEMY_NONE
        je      enemy_pair_next
        cmp     byte [di+1], ESTATE_INACTIVE
        je      enemy_pair_next
        cmp     byte [di+1], ESTATE_FLAT
        je      enemy_pair_next

        push    word [si+2]
        push    word [si+5]
        push    word 16
        push    word 16
        push    word [di+2]
        push    word [di+5]
        push    word 16
        push    word 16
        call    RectsOverlap
        test    ax, ax
        jz      enemy_pair_next

        ; If SI is a sliding shell, defeat DI (+500 points)
        cmp     byte [si+1], ESTATE_SLIDE
        jne     enemy_pair_turn
        mov     byte [di], ENEMY_NONE
        push    word 500
        call    AddScore16
        push    word snd_stomp
        call    PlaySound
        jmp     enemy_pair_next

enemy_pair_turn:
        ; Walking enemies turn around when meeting another enemy
        cmp     byte [si+1], ESTATE_WALK
        jne     enemy_pair_next
        cmp     byte [di+1], ESTATE_SLIDE
        je      enemy_pair_next
        xor     byte [si+12], 1

enemy_pair_next:
        add     di, ENEMY_REC_SIZE
        inc     dx
        cmp     dx, MAX_ENEMIES
        jb      enemy_pair_loop

enemy_next:
        add     si, ENEMY_REC_SIZE
        inc     cx
        cmp     cx, MAX_ENEMIES
        jb      enemy_loop

        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: CheckHeroEnemyCollisions
; Purpose: Resolves Mario colliding with active enemies/shells (Section 5.5, 5.6).
; Inputs: hero variables, enemy_table.
; Outputs: Score, hero state, or enemy state updated.
; Registers changed: None.
CheckHeroEnemyCollisions:
        push    ax
        push    bx
        push    cx
        push    si

        mov     si, enemy_table
        xor     cx, cx
hero_enemy_loop:
        cmp     byte [si], ENEMY_NONE
        jne     he_slot_used
        jmp     he_next
he_slot_used:
        cmp     byte [si+1], ESTATE_INACTIVE
        jne     he_slot_active
        jmp     he_next
he_slot_active:
        cmp     byte [si+1], ESTATE_FLAT
        jne     he_not_flat
        jmp     he_next
he_not_flat:

        ; Special handling for stationary Koopa shell (Section 5.5)
        cmp     byte [si+1], ESTATE_SHELL
        jne     he_normal_enemy

        call    GetHeroHeight           ; AX = hero height (16 or 32)
        mov     bx, [hero_y]
        sub     bx, ax
        mov     dx, [hero_x]
        add     dx, 2
        push    dx
        push    bx
        push    word 12
        push    ax                      ; reuse height without calling GetHeroHeight twice
        push    word [si+2]
        push    word [si+5]
        push    word 16
        push    word 16
        call    RectsOverlap
        test    ax, ax
        jnz     he_kick_shell
        jmp     he_next

he_kick_shell:
        ; Kick stationary shell (+400 points, 8 frames grace, slides away from Mario)
        mov     byte [si+1], ESTATE_SLIDE
        mov     byte [si+13], 8
        mov     ax, [hero_x]
        cmp     ax, [si+2]
        jg      he_kick_left
        mov     byte [si+12], 1         ; Mario is on left -> shell slides right
        jmp     he_kick_score
he_kick_left:
        mov     byte [si+12], 0         ; Mario is on right -> shell slides left
he_kick_score:
        push    word 400
        call    AddScore16
        push    word snd_stomp
        call    PlaySound
        ; If Mario jumped onto stationary shell, bounce slightly
        cmp     word [hero_vy], 0
        jle     he_kick_done
        mov     ax, [stomp_bounce]
        mov     [hero_vy], ax
        mov     byte [hero_on_ground], 0
he_kick_done:
        jmp     he_next

he_normal_enemy:
        ; If sliding shell still has kick grace frames, ignore Mario
        cmp     byte [si+1], ESTATE_SLIDE
        jne     he_do_stomp_test
        cmp     byte [si+13], 0
        je      he_do_stomp_test
        jmp     he_next

he_do_stomp_test:
        push    word [si+2]
        push    word [si+5]
        push    word 16
        push    word 16
        call    StompOrHurt
        cmp     ax, 1
        je      he_stomped
        cmp     ax, 2
        je      he_hurt
        jmp     he_next

he_stomped:
        call    AwardStompChain
        push    word snd_stomp
        call    PlaySound
        ; Mario bounces up (higher if Space held)
        mov     ax, [stomp_bounce]
        cmp     byte [key_state + KEY_SPACE], 0
        je      he_apply_bounce
        mov     ax, [jump_start_speed]
he_apply_bounce:
        mov     [hero_vy], ax
        mov     byte [hero_on_ground], 0

        cmp     byte [si], ENEMY_GOOMBA
        jne     he_stomp_koopa
        mov     byte [si+1], ESTATE_FLAT
        mov     byte [si+13], 30        ; display flattened for 1 second (30 ticks)
        mov     word [si+8], 0
        jmp     he_next

he_stomp_koopa:
        ; Both walking Koopa and sliding shell become stationary shell
        mov     byte [si+1], ESTATE_SHELL
        mov     word [si+8], 0
        mov     byte [si+13], 0
        jmp     he_next

he_hurt:
        call    HurtHero
        jmp     he_done                 ; only take one hit per frame

he_next:
        add     si, ENEMY_REC_SIZE
        inc     cx
        cmp     cx, MAX_ENEMIES
        jb      hero_enemy_loop
he_done:
        pop     si
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: DrawEnemies
; Purpose: Renders all visible active enemies with walking animation.
; Inputs: enemy_table, tick_count, camera_x.
; Outputs: Enemies drawn.
; Registers changed: None.
DrawEnemies:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si

        mov     si, enemy_table
        xor     cx, cx
draw_enemy_loop:
        cmp     byte [si], ENEMY_NONE
        je      draw_enemy_next

        mov     ax, [si+2]
        sub     ax, [camera_x]          ; screen_x = world_x - camera_x
        cmp     ax, -16
        jle     draw_enemy_next
        cmp     ax, SCREEN_W
        jge     draw_enemy_next

        xor     dx, dx
        cmp     byte [si], ENEMY_GOOMBA
        jne     draw_enemy_koopa

        mov     bx, spr_goomba_walk
        cmp     byte [si+1], ESTATE_FLAT
        jne     draw_goomba_anim
        mov     bx, spr_goomba_flat
        jmp     draw_enemy_do
draw_goomba_anim:
        ; Animate Goomba legs by alternating mirror every 8 ticks
        test    word [tick_count], 8
        jz      draw_enemy_do
        mov     dx, 1
        jmp     draw_enemy_do

draw_enemy_koopa:
        mov     bx, spr_koopa
        cmp     byte [si+1], ESTATE_WALK
        je      draw_koopa_dir
        mov     bx, spr_shell
        jmp     draw_enemy_do
draw_koopa_dir:
        cmp     byte [si+12], 0
        jne     draw_enemy_do
        mov     dx, 1                   ; mirror Koopa when facing left

draw_enemy_do:
        push    ax
        push    word [si+5]
        push    bx
        push    dx
        call    DrawSprite

draw_enemy_next:
        add     si, ENEMY_REC_SIZE
        inc     cx
        cmp     cx, MAX_ENEMIES
        jb      draw_enemy_loop

        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; ============================================================================
; SECTION 12: BLOCKS, COINS, AND MUSHROOM POWER-UP (Module 12)
; ============================================================================

; Procedure: ResetMushroom
; Purpose: Deactivates the mushroom power-up entity.
; Inputs: None.
; Outputs: mush_active = 0.
; Registers changed: None.
ResetMushroom:
        mov     byte [mush_active], 0
        ret


; Procedure: HandleBlockAndCoins
; Purpose: Processes head-hit block reactions and coin tile pickups (Section 5.9).
; Inputs: head_hit, head_hit_col, head_hit_row, hero variables.
; Outputs: working_map, score, coins, and mushroom updated.
; Registers changed: None.
HandleBlockAndCoins:
        push    ax
        push    bx
        push    cx
        push    dx

        ; 1. Check head-hit block trigger
        cmp     byte [head_hit], 0
        jne     handle_head_hit
        jmp     check_map_coins
handle_head_hit:
        mov     byte [head_hit], 0

        mov     ax, [head_hit_row]
        mov     bx, MAP_COLS
        mul     bx
        add     ax, [head_hit_col]
        mov     bx, ax
        mov     al, [working_map + bx]

        cmp     al, 2                   ; Brick block
        jne     not_brick_hit
        cmp     byte [hero_form], 0
        jne     super_break_brick
        push    word snd_bump           ; Small Mario bumps brick
        call    PlaySound
        jmp     check_map_coins
super_break_brick:
        push    word [head_hit_col]
        push    word [head_hit_row]
        push    word 0                  ; Super Mario breaks brick -> sky
        call    SetTileAt
        push    word 50
        call    AddScore16
        push    word snd_brick
        call    PlaySound
        jmp     check_map_coins

not_brick_hit:
        cmp     al, 3                   ; '?' block with coin
        jne     not_coin_qblock
        push    word [head_hit_col]
        push    word [head_hit_row]
        push    word 5                  ; becomes empty block
        call    SetTileAt
        call    AddCoin
        push    word 200
        call    AddScore16
        push    word snd_coin
        call    PlaySound
        jmp     check_map_coins

not_coin_qblock:
        cmp     al, 4                   ; '?' block with mushroom
        jne     check_empty_bump
        push    word [head_hit_col]
        push    word [head_hit_row]
        push    word 5                  ; becomes empty block
        call    SetTileAt
        mov     byte [mush_active], 1
        mov     ax, [head_hit_col]
        shl     ax, 4
        mov     [mush_x], ax
        mov     byte [mush_x_frac], 0
        mov     ax, [head_hit_row]
        dec     ax                      ; spawns directly on top of the block
        shl     ax, 4
        mov     [mush_y], ax
        mov     byte [mush_y_frac], 0
        mov     word [mush_vx], 0100h   ; moves right at 1.0 px/frame
        mov     word [mush_vy], 0
        push    word snd_powerup
        call    PlaySound
        jmp     check_map_coins

check_empty_bump:
        cmp     al, 5                   ; Empty block bump sound
        jne     check_map_coins
        push    word snd_bump
        call    PlaySound

check_map_coins:
        ; 2. Collect free coin tiles (code 11) overlapping Mario's hitbox
        call    GetHeroHeight
        mov     cx, [hero_y]
        sub     cx, ax                  ; top y
        mov     dx, [hero_y]
        dec     dx                      ; bottom y
        mov     bx, [hero_x]
        add     bx, 2                   ; left x

coin_scan_y:
        push    bx
        push    cx
        call    CheckAndCollectCoinAt
        mov     ax, [hero_x]
        add     ax, 13                  ; right x
        push    ax
        push    cx
        call    CheckAndCollectCoinAt
        cmp     cx, dx
        jge     coins_done
        add     cx, 16
        cmp     cx, dx
        jle     coin_scan_y
        mov     cx, dx
        jmp     coin_scan_y
coins_done:
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: CheckAndCollectCoinAt
; Purpose: If tile at world (px, py) is code 11 (coin), turns it to sky and awards +200 & +1 coin.
; Inputs: [bp+6]=px, [bp+4]=py
; Outputs: working_map, score, coins updated.
; Registers changed: None.
CheckAndCollectCoinAt:
        push    bp
        mov     bp, sp
        push    ax
        push    bx

        push    word [bp+6]
        push    word [bp+4]
        call    GetTile
        cmp     ax, 11
        jne     collect_coin_done

        mov     ax, [bp+6]
        shr     ax, 4
        mov     bx, [bp+4]
        shr     bx, 4
        push    ax
        push    bx
        push    word 0
        call    SetTileAt
        call    AddCoin
        push    word 200
        call    AddScore16
        push    word snd_coin
        call    PlaySound
collect_coin_done:
        pop     bx
        pop     ax
        pop     bp
        ret     4


; Procedure: UpdateMushroom
; Purpose: Updates mushroom movement, gravity, wall bouncing, and Mario collection.
; Inputs: mush_active, mush_x, mush_y, hero variables.
; Outputs: Mushroom and Mario state updated.
; Registers changed: None.
UpdateMushroom:
        push    ax
        push    bx
        push    dx

        cmp     byte [mush_active], 0
        jne     mush_is_active
        jmp     mush_done
mush_is_active:

        ; Gravity
        mov     ax, [mush_vy]
        add     ax, [gravity]
        cmp     ax, [max_fall_speed]
        jle     mush_grav_ok
        mov     ax, [max_fall_speed]
mush_grav_ok:
        mov     [mush_vy], ax

        ; Horizontal move
        push    word mush_x
        push    word mush_x_frac
        push    word [mush_vx]
        call    AddVelocity

        cmp     word [mush_vx], 0
        jl      mush_check_left
        mov     bx, [mush_x]
        add     bx, 15
        mov     dx, [mush_y]
        add     dx, 8
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jz      mush_vert
        shr     bx, 4
        shl     bx, 4
        sub     bx, 16
        mov     [mush_x], bx
        mov     word [mush_vx], 0FF00h  ; bounce left (-1.0)
        jmp     mush_vert
mush_check_left:
        mov     bx, [mush_x]
        mov     dx, [mush_y]
        add     dx, 8
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jz      mush_vert
        shr     bx, 4
        inc     bx
        shl     bx, 4
        mov     [mush_x], bx
        mov     word [mush_vx], 0100h   ; bounce right (+1.0)

mush_vert:
        push    word mush_y
        push    word mush_y_frac
        push    word [mush_vy]
        call    AddVelocity

        mov     dx, [mush_y]
        add     dx, 16
        mov     bx, [mush_x]
        add     bx, 2
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jnz     mush_land
        mov     bx, [mush_x]
        add     bx, 13
        push    bx
        push    dx
        call    IsSolidAt
        test    ax, ax
        jz      mush_check_bounds
mush_land:
        mov     ax, [mush_y]
        add     ax, 16
        shr     ax, 4
        shl     ax, 4
        sub     ax, 16
        mov     [mush_y], ax
        mov     byte [mush_y_frac], 0
        mov     word [mush_vy], 0

mush_check_bounds:
        ; Despawn if in pit or left of screen
        cmp     word [mush_y], LEVEL_H
        jl      mush_not_pit
        mov     byte [mush_active], 0
        jmp     mush_done
mush_not_pit:
        mov     ax, [camera_x]
        sub     ax, 16
        cmp     [mush_x], ax
        jge     mush_check_collect
        mov     byte [mush_active], 0
        jmp     mush_done

mush_check_collect:
        call    GetHeroHeight
        mov     bx, [hero_y]
        sub     bx, ax
        mov     dx, [hero_x]
        add     dx, 2
        push    dx
        push    bx
        push    word 12
        push    ax
        push    word [mush_x]
        push    word [mush_y]
        push    word 16
        push    word 16
        call    RectsOverlap
        test    ax, ax
        jz      mush_done

        ; Collected! (+1000 points, Small -> Super Mario with HP=2)
        mov     byte [mush_active], 0
        push    word 1000
        call    AddScore16
        push    word snd_powerup
        call    PlaySound
        cmp     byte [hero_form], 0
        jne     mush_done
        mov     byte [hero_form], 1
        mov     word [hero_hp], 2
        mov     byte [hud_dirty], 1
mush_done:
        pop     dx
        pop     bx
        pop     ax
        ret


; Procedure: DrawMushroom
; Purpose: Draws active mushroom sprite in frame buffer.
; Inputs: mush_active, mush_x, mush_y, camera_x.
; Outputs: Mushroom rendered if visible.
; Registers changed: None.
DrawMushroom:
        push    ax

        cmp     byte [mush_active], 0
        je      draw_mush_done
        mov     ax, [mush_x]
        sub     ax, [camera_x]
        cmp     ax, -16
        jle     draw_mush_done
        cmp     ax, SCREEN_W
        jge     draw_mush_done
        push    ax
        push    word [mush_y]
        push    word spr_mushroom
        push    word 0
        call    DrawSprite
draw_mush_done:
        pop     ax
        ret


; ============================================================================
; SECTION 13: SCORE, HEALTH, LIVES & HUD (Module 13)
; ============================================================================

; Procedure: AddScore16
; Purpose: Adds a 16-bit unsigned value to the 32-bit score (clamped at 999,999).
; Inputs: [bp+4]=points
; Outputs: score_lo, score_hi, hud_dirty updated.
; Registers changed: None.
AddScore16:
        push    bp
        mov     bp, sp
        push    ax

        mov     ax, [bp+4]
        add     [score_lo], ax
        adc     word [score_hi], 0

        ; Clamp at 999,999 = 000F423Fh
        cmp     word [score_hi], 000Fh
        jb      score_ok
        ja      score_clamp
        cmp     word [score_lo], 423Fh
        jbe     score_ok
score_clamp:
        mov     word [score_hi], 000Fh
        mov     word [score_lo], 423Fh
score_ok:
        mov     byte [hud_dirty], 1
        pop     ax
        pop     bp
        ret     2


; Procedure: AddCoin
; Purpose: Increments coin count; at 100 coins resets to 0 and awards +1 life (max 99).
; Inputs: coins_count, lives_count.
; Outputs: coins_count, lives_count, hud_dirty updated.
; Registers changed: None.
AddCoin:
        inc     byte [coins_count]
        cmp     byte [coins_count], 100
        jb      coin_added
        mov     byte [coins_count], 0
        cmp     byte [lives_count], 99
        jae     coin_added
        inc     byte [lives_count]
coin_added:
        mov     byte [hud_dirty], 1
        ret


; Procedure: AwardStompChain
; Purpose: Awards points from stomp_table according to hero_stomp_chain (11+ gives 1-UP).
; Inputs: hero_stomp_chain.
; Outputs: Score or lives updated, hero_stomp_chain incremented.
; Registers changed: None.
AwardStompChain:
        push    bx

        mov     bl, [hero_stomp_chain]
        xor     bh, bh
        cmp     bx, 10
        jae     stomp_one_up
        shl     bx, 1
        push    word [stomp_score_table + bx]
        call    AddScore16
        inc     byte [hero_stomp_chain]
        jmp     stomp_award_done
stomp_one_up:
        cmp     byte [lives_count], 99
        jae     stomp_award_done
        inc     byte [lives_count]
        mov     byte [hud_dirty], 1
stomp_award_done:
        pop     bx
        ret


; Procedure: HurtHero
; Purpose: Shrinks Super Mario with 60 ticks (2 s) invulnerability, or kills Small Mario.
; Inputs: hero_form, hero_hp.
; Outputs: hero_form, hero_hp, hero_invuln or game_state updated.
; Registers changed: None.
HurtHero:
        cmp     byte [hero_form], 0
        je      hurt_kill_small
        mov     byte [hero_form], 0
        mov     word [hero_hp], 1
        mov     word [hero_invuln], 60  ; 2 seconds at 30 Hz
        mov     byte [hud_dirty], 1
        push    word snd_hurt
        call    PlaySound
        ret
hurt_kill_small:
        mov     word [hero_hp], 0
        mov     byte [hud_dirty], 1
        mov     byte [death_by_pit], 0
        mov     byte [game_state], STATE_DYING
        ret


; Procedure: DrawNumber
; Purpose: Prints a 16-bit unsigned integer zero-padded to N digits.
; Inputs: [bp+12]=row, [bp+10]=col, [bp+8]=colour, [bp+6]=val, [bp+4]=digits
; Outputs: Number drawn into frame buffer.
; Registers changed: None.
DrawNumber:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si

        mov     ax, [bp+6]
        mov     cx, [bp+4]
        mov     si, cx
        mov     bx, 10
digit_divide_loop:
        xor     dx, dx
        div     bx
        push    dx
        loop    digit_divide_loop

        mov     bx, number_text
        mov     cx, si
digit_store_loop:
        pop     dx
        add     dl, '0'
        mov     [bx], dl
        inc     bx
        loop    digit_store_loop
        mov     byte [bx], 0

        push    word [bp+12]
        push    word [bp+10]
        push    word [bp+8]
        push    word number_text
        call    PrintText

        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     10


; Procedure: DrawScore32
; Purpose: Prints the 32-bit score (score_hi:score_lo) as 6 zero-padded digits.
; Inputs: [bp+8]=row, [bp+6]=col, [bp+4]=colour
; Outputs: 6-digit score drawn into frame buffer.
; Registers changed: None.
DrawScore32:
        push    bp
        mov     bp, sp
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di

        mov     ax, [score_lo]
        mov     dx, [score_hi]
        mov     cx, 6
        mov     di, 10
score32_div_loop:
        ; 32-bit division DX:AX / 10 -> quotient DX:AX, remainder DX
        push    ax
        mov     ax, dx
        xor     dx, dx
        div     di                      ; AX = high quotient, DX = high remainder
        mov     si, ax                  ; save high quotient
        pop     ax
        div     di                      ; AX = low quotient, DX = final remainder
        push    dx                      ; push remainder digit
        mov     dx, si                  ; restore high quotient into DX
        loop    score32_div_loop

        mov     bx, number_text
        mov     cx, 6
score32_store_loop:
        pop     dx
        add     dl, '0'
        mov     [bx], dl
        inc     bx
        loop    score32_store_loop
        mov     byte [bx], 0

        push    word [bp+8]
        push    word [bp+6]
        push    word [bp+4]
        push    word number_text
        call    PrintText

        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        pop     bp
        ret     6


; Procedure: DrawHUD
; Purpose: Renders the top 16px HUD strip (SCORE, COINS, WORLD, TIME, LIVES, HEALTH).
; Inputs: score_lo/hi, coins_count, game_time, lives_count, hero_hp.
; Outputs: HUD drawn at top of frame buffer.
; Registers changed: None.
DrawHUD:
        push    ax

        push    word 0
        push    word 0
        push    word SCREEN_W
        push    word 16
        push    word [color_black]
        call    DrawRect

        ; Row 0 labels
        push    word 0
        push    word 0
        push    word [color_yellow]
        push    word txt_h_score
        call    PrintText
        push    word 0
        push    word 8
        push    word [color_yellow]
        push    word txt_h_coins
        call    PrintText
        push    word 0
        push    word 15
        push    word [color_yellow]
        push    word txt_h_world
        call    PrintText
        push    word 0
        push    word 22
        push    word [color_yellow]
        push    word txt_h_time
        call    PrintText
        push    word 0
        push    word 28
        push    word [color_yellow]
        push    word txt_h_lives
        call    PrintText
        push    word 0
        push    word 34
        push    word [color_yellow]
        push    word txt_h_health
        call    PrintText

        ; Row 1 values
        push    word 1
        push    word 0
        push    word [color_white]
        call    DrawScore32

        push    word 1
        push    word 8
        push    word [color_white]
        push    word txt_x_prefix
        call    PrintText
        xor     ah, ah
        mov     al, [coins_count]
        push    word 1
        push    word 9
        push    word [color_white]
        push    ax
        push    word 2
        call    DrawNumber

        push    word 1
        push    word 15
        push    word [color_white]
        push    word txt_v_world
        call    PrintText

        push    word 1
        push    word 22
        push    word [color_white]
        push    word [game_time]
        push    word 3
        call    DrawNumber

        push    word 1
        push    word 28
        push    word [color_white]
        push    word txt_x_prefix
        call    PrintText
        xor     ah, ah
        mov     al, [lives_count]
        push    word 1
        push    word 29
        push    word [color_white]
        push    ax
        push    word 1
        call    DrawNumber

        ; Hearts
        mov     ax, heart_empty
        cmp     word [hero_hp], 1
        jb      hud_first_heart
        mov     ax, heart_full
hud_first_heart:
        push    word 272
        push    word 8
        push    ax
        call    DrawShapes

        mov     ax, heart_empty
        cmp     word [hero_hp], 2
        jb      hud_second_heart
        mov     ax, heart_full
hud_second_heart:
        push    word 284
        push    word 8
        push    ax
        call    DrawShapes

        pop     ax
        ret


; Procedure: RefreshHudImage
; Purpose: Renders HUD once and caches its 5120 bytes in hud_image.
; Inputs: HUD variables.
; Outputs: hud_image updated.
; Registers changed: None.
RefreshHudImage:
        push    ax
        push    cx
        push    si
        push    di
        push    ds
        push    es

        call    DrawHUD
        mov     ax, [fb_seg]
        mov     ds, ax
        mov     ax, cs
        mov     es, ax
        xor     si, si
        mov     di, hud_image
        mov     cx, 2560
        cld
        rep movsw

        pop     es
        pop     ds
        pop     di
        pop     si
        pop     cx
        pop     ax
        ret


; Procedure: ShowHud
; Purpose: Blits cached hud_image into rows 0..15 of the frame buffer.
; Inputs: hud_image.
; Outputs: HUD copied into frame buffer.
; Registers changed: None.
ShowHud:
        push    ax
        push    cx
        push    si
        push    di
        push    es

        mov     ax, [fb_seg]
        mov     es, ax
        mov     si, hud_image
        xor     di, di
        mov     cx, 2560
        cld
        rep movsw

        pop     es
        pop     di
        pop     si
        pop     cx
        pop     ax
        ret


; ============================================================================
; SECTION 14: GAME STATES & SCREENS (Modules 14, 15)
; ============================================================================

; Procedure: NewGame
; Purpose: Resets score, coins, lives (3), and initializes level 1-1.
; Inputs: None.
; Outputs: Full new game state ready.
; Registers changed: None.
NewGame:
        mov     word [score_lo], 0
        mov     word [score_hi], 0
        mov     byte [coins_count], 0
        mov     byte [lives_count], 3
        call    ResetLevel
        ret


; Procedure: ResetLevel
; Purpose: Resets map, enemies, mushroom, hero, camera, and 300s clock.
; Inputs: None.
; Outputs: Level state reset for current life.
; Registers changed: None.
ResetLevel:
        call    StopSound
        call    ResetMap
        call    ResetEnemies
        call    ResetMushroom
        call    ResetHero
        call    ResetClock
        mov     word [camera_x], 0
        mov     word [hero_min_x], 0
        mov     word [hero_max_x], LEVEL_W - 16
        mov     byte [hud_dirty], 1
        call    ClearKeyEvents
        ret


; Procedure: StateTitle
; Purpose: Runs Title Screen menu (START GAME / EXIT).
; Inputs: key_event.
; Outputs: game_state set to STATE_PLAYING or STATE_EXIT.
; Registers changed: None.
StateTitle:
        push    ax

        call    StopSound
        call    ClearKeyEvents
title_loop:
        call    DrawTitleScreen
        call    PresentFrame
        call    WaitForKey

        cmp     al, KEY_UP
        jne     title_not_up
        mov     byte [selected], 0
        push    word snd_coin
        call    PlaySound
        jmp     title_loop
title_not_up:
        cmp     al, KEY_DOWN
        jne     title_not_down
        mov     byte [selected], 1
        push    word snd_coin
        call    PlaySound
        jmp     title_loop
title_not_down:
        cmp     al, KEY_ENTER
        je      title_enter
        cmp     al, KEY_ESC
        jne     title_loop
        mov     byte [game_state], STATE_EXIT
        jmp     title_done

title_enter:
        cmp     byte [selected], 0
        je      title_start_game
        mov     byte [game_state], STATE_EXIT
        jmp     title_done
title_start_game:
        call    NewGame
        mov     byte [game_state], STATE_PLAYING
title_done:
        pop     ax
        ret


; Procedure: StatePlaying
; Purpose: Executes the main gameplay frame loop (Section 5.13).
; Inputs: Keyboard, timer, game entities.
; Outputs: Transitions to PAUSED, DYING, WIN_SEQ, or TITLE.
; Registers changed: None.
StatePlaying:
        push    ax

        push    word [color_black]
        call    ClearFrameBuffer
        mov     byte [hud_dirty], 1
        call    ClearKeyEvents

playing_loop:
        ; 1. Wait for timer tick
        call    WaitForTick

        ; Check Esc or P
        push    word KEY_ESC
        call    WasKeyPressed
        test    al, al
        jz      play_check_pause
        mov     byte [game_state], STATE_TITLE
        jmp     playing_done
play_check_pause:
        push    word KEY_P
        call    WasKeyPressed
        test    al, al
        jz      play_step_entities
        mov     byte [game_state], STATE_PAUSED
        jmp     playing_done

play_step_entities:
        ; 2 & 3. Update Mario
        mov     ax, [camera_x]
        mov     [hero_min_x], ax
        call    UpdateHero

        ; 4. Update Enemies & Mushroom
        call    UpdateEnemies
        call    UpdateMushroom

        ; 5. Resolve Mario vs Enemies, Blocks & Coins
        call    CheckHeroEnemyCollisions
        cmp     byte [game_state], STATE_PLAYING
        jne     playing_done
        call    HandleBlockAndCoins

        ; 6. Clock & Invulnerability
        call    UpdateGameClock
        jnc     play_clock_unchanged
        mov     byte [hud_dirty], 1
play_clock_unchanged:
        cmp     word [hero_invuln], 0
        je      play_check_death
        dec     word [hero_invuln]

play_check_death:
        ; 7. Check Pit, Time=0, or Flag Pole
        cmp     byte [hero_pit], 0
        je      play_check_time
        mov     byte [death_by_pit], 1
        mov     byte [game_state], STATE_DYING
        jmp     playing_done
play_check_time:
        cmp     word [game_time], 0
        jne     play_check_flag
        mov     byte [death_by_pit], 0
        mov     byte [game_state], STATE_DYING
        jmp     playing_done
play_check_flag:
        cmp     byte [hero_touch_flag], 0
        je      play_update_cam
        mov     byte [game_state], STATE_WIN_SEQ
        jmp     playing_done

play_update_cam:
        ; 8. Camera
        call    UpdateCamera

        ; 9. Render Frame
        cmp     byte [hud_dirty], 0
        je      play_hud_clean
        call    RefreshHudImage
        mov     byte [hud_dirty], 0
play_hud_clean:
        push    word [camera_x]
        call    DrawMap
        call    DrawMushroom
        call    DrawEnemies
        call    DrawHero
        call    ShowHud

        ; 10. Present Frame
        call    PresentFrame
        jmp     playing_loop

playing_done:
        pop     ax
        ret


; Procedure: StatePaused
; Purpose: Freezes gameplay and displays PAUSED overlay until P or Esc.
; Inputs: key_event.
; Outputs: game_state = STATE_PLAYING or STATE_TITLE.
; Registers changed: None.
StatePaused:
        push    ax

        call    StopSound

        ; Draw PAUSED box over current frame buffer
        push    word 96
        push    word 76
        push    word 128
        push    word 48
        push    word [color_white]
        call    DrawRect
        push    word 98
        push    word 78
        push    word 124
        push    word 44
        push    word [color_black]
        call    DrawRect

        push    word 11
        push    word 14
        push    word [color_yellow]
        push    word txt_paused
        call    PrintText
        push    word 13
        push    word 13
        push    word [color_white]
        push    word txt_resume
        call    PrintText
        call    PresentFrame

        call    ClearKeyEvents
paused_wait:
        call    WaitForKey
        cmp     al, KEY_P
        jne     paused_not_p
        mov     byte [game_state], STATE_PLAYING
        jmp     paused_done
paused_not_p:
        cmp     al, KEY_ESC
        jne     paused_wait
        mov     byte [game_state], STATE_TITLE
paused_done:
        pop     ax
        ret


; Procedure: StateDying
; Purpose: Plays 1.5 s death animation & sound (Section 5.8), decrements lives.
; Inputs: death_by_pit, lives_count.
; Outputs: game_state = STATE_LIFE_LOST or STATE_GAME_OVER.
; Registers changed: None.
StateDying:
        push    ax
        push    cx

        push    word snd_die
        call    PlaySound

        mov     word [hero_vx], 0
        mov     word [hero_vy], 0
        cmp     byte [death_by_pit], 0
        jne     dying_start_anim
        mov     word [hero_vy], 0FB00h  ; -5.0 upward hop (~48px peak)

dying_start_anim:
        mov     cx, 45                  ; 45 ticks = 1.5 seconds
dying_loop:
        call    WaitForTick
        mov     ax, [hero_vy]
        add     ax, [gravity]
        cmp     ax, [max_fall_speed]
        jle     dying_grav_ok
        mov     ax, [max_fall_speed]
dying_grav_ok:
        mov     [hero_vy], ax
        push    word hero_y
        push    word hero_y_frac
        push    word [hero_vy]
        call    AddVelocity

        push    word [camera_x]
        call    DrawMap
        call    DrawEnemies
        ; Draw jumping Mario directly without ground/pose check
        mov     ax, [hero_x]
        sub     ax, [camera_x]
        mov     dx, [hero_y]
        sub     dx, 16
        push    ax
        push    dx
        push    word spr_mario_jump
        push    word 0
        call    DrawSprite
        call    ShowHud
        call    PresentFrame
        loop    dying_loop

        dec     byte [lives_count]
        cmp     byte [lives_count], 0
        je      dying_no_lives
        mov     byte [game_state], STATE_LIFE_LOST
        jmp     dying_done
dying_no_lives:
        mov     byte [game_state], STATE_GAME_OVER
dying_done:
        pop     cx
        pop     ax
        ret


; Procedure: StateLifeLost
; Purpose: Displays "WORLD 1-1 / Mario x N / LIVES LEFT" for 2 seconds, resets level.
; Inputs: lives_count.
; Outputs: game_state = STATE_PLAYING.
; Registers changed: None.
StateLifeLost:
        push    ax
        push    cx

        call    StopSound
        push    word [color_black]
        call    ClearFrameBuffer

        push    word 7
        push    word 15
        push    word [color_white]
        push    word txt_world_banner
        call    PrintText

        push    word 112
        push    word 96
        push    word spr_mario_stand
        push    word 0
        call    DrawSprite

        push    word 13
        push    word 18
        push    word [color_white]
        push    word txt_x_spaced
        call    PrintText

        xor     ah, ah
        mov     al, [lives_count]
        push    word 13
        push    word 21
        push    word [color_white]
        push    ax
        push    word 1
        call    DrawNumber

        push    word 17
        push    word 15
        push    word [color_yellow]
        push    word txt_lives_left
        call    PrintText

        call    PresentFrame

        mov     cx, 60                  ; 60 ticks = 2.0 seconds
life_lost_wait:
        call    WaitForTick
        loop    life_lost_wait

        call    ResetLevel
        mov     byte [game_state], STATE_PLAYING
        pop     cx
        pop     ax
        ret


; Procedure: StateWinSequence
; Purpose: Plays victory fanfare, awards flag height points, slides down pole.
; Inputs: hero_flag_row.
; Outputs: score updated, game_state = STATE_LVL_COMP.
; Registers changed: None.
StateWinSequence:
        push    ax
        push    bx
        push    cx

        push    word snd_win
        call    PlaySound

        ; Award flag pole points by row (Section 5.4)
        mov     al, [hero_flag_row]
        mov     bx, 100
        cmp     al, 3
        ja      flag_not_top
        mov     bx, 5000
        jmp     flag_add_pts
flag_not_top:
        cmp     al, 4
        jne     flag_not_r4
        mov     bx, 2000
        jmp     flag_add_pts
flag_not_r4:
        cmp     al, 5
        jne     flag_not_r5
        mov     bx, 800
        jmp     flag_add_pts
flag_not_r5:
        cmp     al, 7
        ja      flag_add_pts
        mov     bx, 400
flag_add_pts:
        push    bx
        call    AddScore16
        call    RefreshHudImage

        ; Slide down flag pole for ~1 second (30 ticks)
        mov     cx, 30
win_slide_loop:
        call    WaitForTick
        cmp     word [hero_y], 144      ; base block top is row 9 * 16 = 144
        jge     win_slide_render
        add     word [hero_y], 3
        cmp     word [hero_y], 144
        jle     win_slide_render
        mov     word [hero_y], 144
win_slide_render:
        push    word [camera_x]
        call    DrawMap
        call    DrawHero
        call    ShowHud
        call    PresentFrame
        loop    win_slide_loop

        ; Brief walk toward castle end (25 ticks)
        mov     cx, 25
win_walk_loop:
        call    WaitForTick
        add     word [hero_x], 1
        mov     word [hero_vx], 0100h
        mov     byte [hero_on_ground], 1
        push    word [camera_x]
        call    DrawMap
        call    DrawHero
        call    ShowHud
        call    PresentFrame
        loop    win_walk_loop

        call    StopSound
        mov     byte [game_state], STATE_LVL_COMP
        pop     cx
        pop     bx
        pop     ax
        ret


; Procedure: StateLevelComplete
; Purpose: Computes time bonus (time_left * 50), adds to score, waits for Enter.
; Inputs: game_time, coins_count, score_lo/hi.
; Outputs: game_state = STATE_TITLE.
; Registers changed: None.
StateLevelComplete:
        push    ax
        push    bx
        push    dx

        ; Compute time bonus = game_time * 50
        mov     ax, [game_time]
        mov     bx, 50
        mul     bx                      ; AX = bonus (max 300 * 50 = 15000)
        mov     [win_bonus], ax
        push    ax
        call    AddScore16

        push    word [color_black]
        call    ClearFrameBuffer

        ; Yellow border frame
        push    word 20
        push    word 16
        push    word 280
        push    word 168
        push    word [color_yellow]
        call    DrawRect
        push    word 22
        push    word 18
        push    word 276
        push    word 164
        push    word [color_black]
        call    DrawRect

        push    word 4
        push    word 13
        push    word [color_yellow]
        push    word txt_lvl_comp
        call    PrintText

        push    word 8
        push    word 8
        push    word [color_white]
        push    word txt_lc_coins
        call    PrintText
        xor     ah, ah
        mov     al, [coins_count]
        push    word 8
        push    word 22
        push    word [color_white]
        push    ax
        push    word 2
        call    DrawNumber

        push    word 10
        push    word 8
        push    word [color_white]
        push    word txt_lc_time
        call    PrintText
        push    word 10
        push    word 22
        push    word [color_white]
        push    word [game_time]
        push    word 3
        call    DrawNumber

        push    word 12
        push    word 8
        push    word [color_white]
        push    word txt_lc_bonus
        call    PrintText
        push    word 12
        push    word 22
        push    word [color_white]
        push    word [win_bonus]
        push    word 5
        call    DrawNumber

        push    word 15
        push    word 8
        push    word [color_yellow]
        push    word txt_lc_final
        call    PrintText
        push    word 15
        push    word 22
        push    word [color_yellow]
        call    DrawScore32

        push    word 19
        push    word 8
        push    word [color_green]
        push    word txt_press_enter
        call    PrintText

        call    PresentFrame
        call    ClearKeyEvents
lc_wait_enter:
        call    WaitForKey
        cmp     al, KEY_ENTER
        jne     lc_wait_enter

        mov     byte [game_state], STATE_TITLE
        pop     dx
        pop     bx
        pop     ax
        ret


; Procedure: StateGameOver
; Purpose: Displays Game Over screen with final score and waits for Enter.
; Inputs: score_lo/hi, coins_count.
; Outputs: game_state = STATE_TITLE.
; Registers changed: None.
StateGameOver:
        push    ax

        call    StopSound
        push    word [color_black]
        call    ClearFrameBuffer

        ; Red border frame
        push    word 24
        push    word 20
        push    word 272
        push    word 160
        push    word [color_red]
        call    DrawRect
        push    word 26
        push    word 22
        push    word 268
        push    word 156
        push    word [color_black]
        call    DrawRect

        push    word 6
        push    word 15
        push    word [color_red]
        push    word txt_game_over
        call    PrintText

        push    word 10
        push    word 10
        push    word [color_white]
        push    word txt_go_score
        call    PrintText
        push    word 10
        push    word 23
        push    word [color_white]
        call    DrawScore32

        push    word 13
        push    word 10
        push    word [color_yellow]
        push    word txt_go_coins
        call    PrintText
        xor     ah, ah
        mov     al, [coins_count]
        push    word 13
        push    word 17
        push    word [color_yellow]
        push    ax
        push    word 2
        call    DrawNumber

        push    word 17
        push    word 8
        push    word [color_green]
        push    word txt_press_enter
        call    PrintText

        call    PresentFrame
        call    ClearKeyEvents
go_wait_enter:
        call    WaitForKey
        cmp     al, KEY_ENTER
        jne     go_wait_enter

        mov     byte [game_state], STATE_TITLE
        pop     ax
        ret


; Procedure: DrawTitleScreen
; Purpose: Draws the Title Screen with brick frame, banner, menu box, Mario & Goomba.
; Inputs: selected.
; Outputs: Title screen rendered into frame buffer.
; Registers changed: None.
DrawTitleScreen:
        push    si

        push    word [color_black]
        call    ClearFrameBuffer
        push    word 0
        push    word 0
        push    word SCREEN_W
        push    word LEVEL_H
        push    word [color_sky]
        call    DrawRect

        mov     si, 0
top_bottom_loop:
        push    word 2
        push    si
        push    word 0
        call    BlitTile
        push    word 2
        push    si
        push    word 176
        call    BlitTile
        add     si, 16
        cmp     si, SCREEN_W
        jb      top_bottom_loop

        mov     si, 16
left_right_loop:
        push    word 2
        push    word 0
        push    si
        call    BlitTile
        push    word 2
        push    word 304
        push    si
        call    BlitTile
        add     si, 16
        cmp     si, 176
        jb      left_right_loop

        push    word 16
        push    word 144
        push    word 288
        push    word 4
        push    word [color_grass]
        call    DrawRect
        push    word 16
        push    word 148
        push    word 288
        push    word 28
        push    word [color_dirt]
        call    DrawRect

        push    word 60
        push    word 24
        push    word 200
        push    word 40
        push    word [color_white]
        call    DrawRect
        push    word 62
        push    word 26
        push    word 196
        push    word 36
        push    word [color_red]
        call    DrawRect

        push    word 64
        push    word 88
        push    word 192
        push    word 48
        push    word [color_white]
        call    DrawRect
        push    word 66
        push    word 90
        push    word 188
        push    word 44
        push    word [color_black]
        call    DrawRect

        push    word 24
        push    word 128
        push    word spr_mario_stand
        push    word 0
        call    DrawSprite
        push    word 280
        push    word 128
        push    word spr_goomba_walk
        push    word 0
        call    DrawSprite

        push    word 4
        push    word 14
        push    word [color_white]
        push    word txt_title
        call    PrintText
        push    word 6
        push    word 14
        push    word [color_yellow]
        push    word txt_engine
        call    PrintText
        push    word 13
        push    word 14
        push    word [color_white]
        push    word txt_start
        call    PrintText
        push    word 15
        push    word 14
        push    word [color_white]
        push    word txt_exit
        call    PrintText
        push    word 19
        push    word 7
        push    word [color_white]
        push    word txt_hint
        call    PrintText
        push    word 21
        push    word 4
        push    word [color_yellow]
        push    word txt_team
        call    PrintText

        call    DrawMenuArrow

        pop     si
        ret


; Procedure: DrawMenuArrow
; Purpose: Draws menu selection cursor beside START GAME or EXIT.
; Inputs: selected.
; Outputs: Cursor drawn into frame buffer.
; Registers changed: None.
DrawMenuArrow:
        push    bx

        mov     bx, 13
        cmp     byte [selected], 0
        je      arrow_place
        mov     bx, 15
arrow_place:
        push    bx
        push    word 12
        push    word [color_yellow]
        push    word txt_arrow
        call    PrintText

        pop     bx
        ret


; ============================================================================
; SECTION 15: DATA SECTION
; ============================================================================

game_state      db STATE_TITLE
selected        db 0
fb_seg          dw 0
old_int09       dw 0, 0
key_after_prefix db 0
tick_count      dw 0
last_tick       dw 0
clock_base      dw 0
game_time       dw 300
timer_divisor   dw 39772
bios_acc        dw 0
old_int08       dw 0, 0

; PC Speaker Sound Sequencer Data (PIT divisor = 1193182 / freq_hz, duration in ticks)
sound_ptr       dw 0
sound_timer     db 0

snd_jump:       dw 3619, 1, 2711, 1, 2031, 2, 1612, 2, 0
snd_coin:       dw 1207, 2, 905, 5, 0
snd_stomp:      dw 2415, 1, 1809, 1, 1207, 2, 0
snd_brick:      dw 6833, 1, 9108, 2, 0
snd_bump:       dw 7954, 2, 0
snd_powerup:    dw 3619, 1, 2873, 1, 2415, 1, 1809, 1, 1436, 1, 1207, 2, 905, 3, 0
snd_hurt:       dw 1809, 1, 2415, 1, 3619, 2, 4831, 2, 0
snd_die:        dw 2415, 2, 1809, 2, 2031, 2, 2415, 2, 3043, 3, 3619, 4, 4831, 6, 0
snd_win:        dw 3043, 2, 2415, 2, 1809, 2, 1521, 3, 1809, 2, 1521, 3, 1207, 6, 905, 8, 0

state_jump_table:
                dw StateTitle
                dw StatePlaying
                dw StatePaused
                dw StateDying
                dw StateLifeLost
                dw StateWinSequence
                dw StateLevelComplete
                dw StateGameOver

; Score, Coins & Lives
score_lo        dw 0
score_hi        dw 0
coins_count     db 0
lives_count     db 3
win_bonus       dw 0
death_by_pit    db 0

; Stomp chain table (100 to 8000, 11th+ = 1-UP)
stomp_score_table dw 100, 200, 400, 500, 800, 1000, 2000, 4000, 5000, 8000

; Hero variables
hero_x          dw 32
hero_x_frac     db 0
hero_y          dw 160
hero_y_frac     db 0
hero_vx         dw 0
hero_vy         dw 0
hero_on_ground  db 1
hero_facing     db 1
hero_form       db 0
hero_hp         dw 1
hero_invuln     dw 0
hero_stomp_chain db 0
hero_min_x      dw 0
hero_max_x      dw LEVEL_W - 16
hero_prev_y     dw 160
hero_pit        db 0
hero_touch_flag db 0
hero_flag_row   db 0
head_hit        db 0
head_hit_col    dw 0
head_hit_row    dw 0
camera_x        dw 0
hud_dirty       db 1

; Mushroom variables
mush_active     db 0
mush_x          dw 0
mush_x_frac     db 0
mush_y          dw 0
mush_y_frac     db 0
mush_vx         dw 0100h
mush_vy         dw 0

; Physics constants (Appendix A.5, 8.8 fixed point, 30 Hz)
walk_accel      dw 0020h                ; 0.125
friction        dw 0010h                ; 0.0625
brake_decel     dw 0040h                ; 0.25
max_walk_speed  dw 0180h                ; 1.5
max_run_speed   dw 0280h                ; 2.5
gravity         dw 0040h                ; 0.25
jump_start_speed dw 0FA80h              ; -5.5
jump_cutoff_speed dw 0FE00h             ; -2.0
max_fall_speed  dw 0400h                ; 4.0
stomp_bounce    dw 0FD00h               ; -3.0
goomba_speed    dw 0080h                ; 0.5
koopa_speed     dw 00C0h                ; 0.75
shell_slide_speed dw 0300h              ; 3.0

; Initial Enemy Placement Table (6 Goombas, 3 Koopas + 1 empty slot across 80-col map)
; Record: type(1), state(1), x(2), x_frac(1), y(2), y_frac(1), vx(2), vy(2), dir(1), timer(1)
enemy_init_table:
                db ENEMY_GOOMBA, ESTATE_INACTIVE
                dw 176
                db 0
                dw 144
                db 0
                dw 0, 0
                db 0, 0

                db ENEMY_GOOMBA, ESTATE_INACTIVE
                dw 288
                db 0
                dw 144
                db 0
                dw 0, 0
                db 0, 0

                db ENEMY_GOOMBA, ESTATE_INACTIVE
                dw 416
                db 0
                dw 144
                db 0
                dw 0, 0
                db 0, 0

                db ENEMY_KOOPA, ESTATE_INACTIVE
                dw 608
                db 0
                dw 144
                db 0
                dw 0, 0
                db 0, 0

                db ENEMY_GOOMBA, ESTATE_INACTIVE
                dw 720                  ; on elevated bridge (row 6 -> feet at row 6*16=96, top=80)
                db 0
                dw 80
                db 0
                dw 0, 0
                db 0, 0

                db ENEMY_GOOMBA, ESTATE_INACTIVE
                dw 768
                db 0
                dw 144
                db 0
                dw 0, 0
                db 0, 0

                db ENEMY_KOOPA, ESTATE_INACTIVE
                dw 880
                db 0
                dw 144
                db 0
                dw 0, 0
                db 0, 0

                db ENEMY_GOOMBA, ESTATE_INACTIVE
                dw 1056
                db 0
                dw 144
                db 0
                dw 0, 0
                db 0, 0

                db ENEMY_KOOPA, ESTATE_INACTIVE
                dw 1104
                db 0
                dw 144
                db 0
                dw 0, 0
                db 0, 0

                times (1 * ENEMY_REC_SIZE) db 0

enemy_table     times (MAX_ENEMIES * ENEMY_REC_SIZE) db 0

; Solid tiles table (1 = solid)
;                          0  1  2  3  4  5  6  7  8  9 10 11 12
tile_solid_table db        0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0

hero_sprite_table dw spr_mario_stand, spr_mario_run, spr_mario_run2, spr_mario_jump
                  dw spr_super_stand, spr_super_run, spr_super_run2, spr_super_jump

; VGA Palette Colours
color_black     dw 0
color_dirt      dw 6
color_grass     dw 2
color_sky       dw 9
color_red       dw 12
color_yellow    dw 14
color_white     dw 15
color_grey      dw 8
color_green     dw 10

; Strings
txt_title       db 'SUPER MARIO', 0
txt_engine      db 'E N G I N E', 0
txt_start       db 'START GAME', 0
txt_exit        db 'EXIT', 0
txt_hint        db 'UP/DOWN: SELECT  ENTER: OK', 0
txt_team        db 'Group  | Aamash, Azan, Furqan', 0
txt_arrow       db '>', 0
msg_no_memory   db 'Not enough memory for frame buffer.', 13, 10, '$'

txt_h_score     db 'SCORE', 0
txt_h_coins     db 'COINS', 0
txt_h_world     db 'WORLD', 0
txt_h_time      db 'TIME', 0
txt_h_lives     db 'LIVES', 0
txt_h_health    db 'HEALTH', 0
txt_v_world     db '1-1', 0
txt_x_prefix    db 'x', 0
txt_x_spaced    db 'x ', 0

txt_paused      db 'P A U S E D', 0
txt_resume      db 'Press P to resume', 0
txt_world_banner db 'WORLD 1-1', 0
txt_lives_left  db 'LIVES LEFT', 0
txt_lvl_comp    db 'LEVEL COMPLETE!', 0
txt_lc_coins    db 'COINS:', 0
txt_lc_time     db 'TIME LEFT:', 0
txt_lc_bonus    db 'TIME BONUS:', 0
txt_lc_final    db 'FINAL SCORE:', 0
txt_game_over   db 'G A M E   O V E R', 0
txt_go_score    db 'FINAL SCORE:', 0
txt_go_coins    db 'COINS:', 0
txt_press_enter db 'Press ENTER to continue', 0

; Heart icons (8x7)
heart_full      dw 5
                dw 0, 0, 3, 3, 12
                dw 5, 0, 3, 3, 12
                dw 0, 2, 8, 3, 12
                dw 1, 5, 6, 1, 12
                dw 3, 6, 2, 1, 12
heart_empty     dw 5
                dw 0, 0, 3, 3, 8
                dw 5, 0, 3, 3, 8
                dw 0, 2, 8, 3, 8
                dw 1, 5, 6, 1, 8
                dw 3, 6, 2, 1, 8

; Tile definitions
tile_sky        dw 0
tile_ground     dw 2
                dw 0,  0, 16,  4, 2
                dw 0,  4, 16, 12, 6
tile_brick      dw 11
                dw 0,  0, 16, 16, 4
                dw 0,  3, 16,  1, 0
                dw 0,  7, 16,  1, 0
                dw 0, 11, 16,  1, 0
                dw 0, 15, 16,  1, 0
                dw 8,  0,  1,  3, 0
                dw 4,  4,  1,  3, 0
                dw 12, 4,  1,  3, 0
                dw 8,  8,  1,  3, 0
                dw 4, 12,  1,  3, 0
                dw 12,12,  1,  3, 0
tile_question   dw 6
                dw 0,  0, 16, 16, 0
                dw 1,  1, 14, 14, 14
                dw 5,  3,  6,  2, 0
                dw 9,  5,  2,  2, 0
                dw 7,  7,  3,  2, 0
                dw 7, 10,  2,  2, 0
tile_empty      dw 2
                dw 0,  0, 16, 16, 0
                dw 1,  1, 14, 14, 6
tile_pipe_tl    dw 2
                dw 0,  0, 16, 16, 0
                dw 1,  1, 15, 14, 10
tile_pipe_tr    dw 2
                dw 0,  0, 16, 16, 0
                dw 0,  1, 15, 14, 10
tile_pipe_bl    dw 3
                dw 2,  0, 14, 16, 2
                dw 2,  0,  1, 16, 0
                dw 5,  0,  2, 16, 10
tile_pipe_br    dw 2
                dw 0,  0, 14, 16, 2
                dw 13, 0,  1, 16, 0
tile_stair      dw 2
                dw 0,  0, 16, 16, 0
                dw 1,  1, 14, 14, 7
tile_coin       dw 3
                dw 6,  2,  4, 12, 14
                dw 5,  4,  6,  8, 14
                dw 7,  5,  2,  6, 6
tile_flag       dw 1
                dw 7,  0,  2, 16, 2

tile_shape_table dw tile_sky, tile_ground, tile_brick, tile_question
                 dw tile_question, tile_empty, tile_pipe_tl, tile_pipe_tr
                 dw tile_pipe_bl, tile_pipe_br, tile_stair, tile_coin
                 dw tile_flag

sprite_color_table:
                db 'R', 4
                db 'B', 6
                db 'S', 12
                db 'U', 1
                db 'Y', 14
                db 'W', 15
                db 'K', 16
                db 'G', 2
                db 'L', 10
                db 0, 0

spr_mario_stand:
                db 16
                db '....RRRRR.......'
                db '...RRRRRRRRR....'
                db '...BBBSSBS......'
                db '..BSBSSSBSSS....'
                db '..BSBBSSSBSSS...'
                db '..BBSSSSBBBB....'
                db '....SSSSSSS.....'
                db '...RRURRR.......'
                db '..RRRURRURRR....'
                db '.RRRRUUUURRRR...'
                db '.SSRUYUUYURSS...'
                db '.SSSUUUUUUSSS...'
                db '.SSUUUUUUUUSS...'
                db '...UUU..UUU.....'
                db '..BBB....BBB....'
                db '.BBBB....BBBB...'

spr_mario_run:
                db 16
                db '....RRRRR.......'
                db '...RRRRRRRRR....'
                db '...BBBSSBS......'
                db '..BSBSSSBSSS....'
                db '..BSBBSSSBSSS...'
                db '..BBSSSSBBBB....'
                db '....SSSSSSS.....'
                db '...RRURRR.......'
                db '..RRRURRURRR....'
                db '.RRRRUUUURRRR...'
                db '.SSRUYUUYURRSS..'
                db '..SSUUUUUUUU....'
                db '...UUUUUUUUU....'
                db '..UUUU...UUU....'
                db '.BBB......UUU...'
                db 'BBBB.......BBB..'

spr_mario_run2:
                db 16
                db '....RRRRR.......'
                db '...RRRRRRRRR....'
                db '...BBBSSBS......'
                db '..BSBSSSBSSS....'
                db '..BSBBSSSBSSS...'
                db '..BBSSSSBBBB....'
                db '....SSSSSSS.....'
                db '...RRURRR.......'
                db '..RRRURRURRR....'
                db '.RRRRUUUURRRR...'
                db '.SSRUYUUYURSS...'
                db '..SSUUUUUUUU....'
                db '...UUUUUUUU.....'
                db '....UUUUUU......'
                db '....BBB.BBB.....'
                db '...BBBB.BBBB....'

spr_mario_jump:
                db 16
                db '....RRRRR.......'
                db '...RRRRRRRRR....'
                db '...BBBSSBS......'
                db '..BSBSSSBSSS....'
                db '..BSBBSSSBSSS...'
                db '..BBSSSSBBBB....'
                db '....SSSSSSS.....'
                db 'SS.RRURRRR..SS..'
                db 'SSRRRURRURRR....'
                db '.RRRRUUUURRRR...'
                db '..RRUYUUYURR....'
                db '...UUUUUUUU.....'
                db '..UUUUUUUUUU....'
                db '.UUUU....UUUU...'
                db '.BBB......BBB...'
                db 'BBB........BBB..'

spr_goomba_walk:
                db 16
                db '.....BBBBBB.....'
                db '...BBBBBBBBBB...'
                db '..BBBBBBBBBBBB..'
                db '.BBKKBBBBBBKKBB.'
                db '.BBSKSBBBBSKSBB.'
                db '.BBSSSBBBBSSSBB.'
                db 'BBBBBBBBBBBBBBBB'
                db 'BBBBBBBBBBBBBBBB'
                db '.BBBBBBBBBBBBBB.'
                db '..BBBBSSSSBBBB..'
                db '....SSSSSSSS....'
                db '....SSSSSSSS....'
                db '...KKSSSSSSKK...'
                db '..KKKKSSSSKKKK..'
                db '..KKKKK..KKKKK..'
                db '..KKKKK..KKKKK..'

spr_goomba_flat:
                db 16
                db '................'
                db '................'
                db '................'
                db '................'
                db '................'
                db '................'
                db '................'
                db '................'
                db '................'
                db '................'
                db '....BBBBBBBB....'
                db '..BBBKBBBBKBBB..'
                db '.BBBBBBBBBBBBBB.'
                db 'BBBBBBBBBBBBBBBB'
                db '.KKKKBBBBBBKKKK.'
                db '..KKKK....KKKK..'

spr_koopa:
                db 16
                db '......YYYY......'
                db '.....YYYYYY.....'
                db '.....YKYYYY.....'
                db '.....YYYYYY.....'
                db '......YYYY......'
                db '....GGGGGGGG....'
                db '...GGLGGGGLGG...'
                db '..GGLLLGGLLLGG..'
                db '..GGGLLGGLLGGG..'
                db '..GGLLLGGLLLGG..'
                db '...GGLGGGGLGG...'
                db '....GGGGGGGG....'
                db '...YYY....YYY...'
                db '..YYYY....YYYY..'
                db '..YYYY....YYYY..'
                db '..KKKK....KKKK..'

spr_shell:
                db 16
                db '................'
                db '................'
                db '................'
                db '................'
                db '.....GGGGGG.....'
                db '...GGGGGGGGGG...'
                db '..GGLLGGGGLLGG..'
                db '.GGLLLLGGLLLLGG.'
                db '.GGLLLLGGLLLLGG.'
                db '.GGGLLGGGGLLGGG.'
                db '.WWWWWWWWWWWWWW.'
                db '.WKWWKWWWWKWWKW.'
                db '..WWWWWWWWWWWW..'
                db '................'
                db '................'
                db '................'

spr_mushroom:
                db 16
                db '................'
                db '................'
                db '.....RRRRRR.....'
                db '...RRRRRRRRRR...'
                db '..RRWWRRRRWWRR..'
                db '.RRWWWWRRWWWWRR.'
                db '.RRWWWWRRWWWWRR.'
                db 'RRRRWWRRRRWWRRRR'
                db 'RRRRRRRRRRRRRRRR'
                db 'RRRRRRRRRRRRRRRR'
                db '..WWWWWWWWWWWW..'
                db '....WWKWWKWW....'
                db '....WWKWWKWW....'
                db '....WWWWWWWW....'
                db '.....WWWWWW.....'
                db '................'

spr_super_stand:
                db 32
                db '....RRRRR.......'
                db '...RRRRRRRRR....'
                db '...BBBSSBS......'
                db '..BSBSSSBSSS....'
                db '..BSBBSSSBSSS...'
                db '..BBSSSSBBBB....'
                db '....SSSSSSS.....'
                db '...RRURRR.......'
                db '..RRRURRURRR....'
                db '.RRRRUUUURRRR...'
                db '.SSRUYUUYURSS...'
                db '.SSSUUUUUUSSS...'
                db '.SSUUUUUUUUSS...'
                db '...RRUUUUURR....'
                db '..RRRUUUUURRR...'
                db '..RRRRUUUURRRR..'
                db '..SSRUUUUUURSS..'
                db '..SS.UUUUUU.SS..'
                db '.....UUUUUU.....'
                db '....UUUUUUUU....'
                db '....UUUUUUUU....'
                db '...UUUUUUUUUU...'
                db '...UUUU..UUUU...'
                db '...UUUU..UUUU...'
                db '...UUUU..UUUU...'
                db '...UUUU..UUUU...'
                db '...UUUU..UUUU...'
                db '...UUUU..UUUU...'
                db '..BBBBB..BBBBB..'
                db '.BBBBBB..BBBBBB.'
                db '.BBBBBB..BBBBBB.'
                db '.BBBBBB..BBBBBB.'

spr_super_run:
                db 32
                db '....RRRRR.......'
                db '...RRRRRRRRR....'
                db '...BBBSSBS......'
                db '..BSBSSSBSSS....'
                db '..BSBBSSSBSSS...'
                db '..BBSSSSBBBB....'
                db '....SSSSSSS.....'
                db '...RRURRR.......'
                db '..RRRURRURRR....'
                db '.RRRRUUUURRRR...'
                db '.SSRUYUUYURSS...'
                db '.SSSUUUUUUSSS...'
                db '.SSUUUUUUUUSS...'
                db '...RRUUUUURR....'
                db '..RRRUUUUURRR...'
                db '..RRRRUUUURRRR..'
                db '..SSRUUUUUURSS..'
                db '..SS.UUUUUU.SS..'
                db '.....UUUUUU.....'
                db '....UUUUUUUU....'
                db '....UUUUUUUU....'
                db '...UUUUUUUUUU...'
                db '..UUUU...UUUU...'
                db '.UUUU.....UUUU..'
                db '.UUUU......UUUU.'
                db 'UUUU........UUU.'
                db 'UUUU.........UU.'
                db 'UUU..........UU.'
                db 'BBBBB.....BBBBB.'
                db 'BBBBB.....BBBBB.'
                db 'BBBBB.....BBBBB.'
                db 'BBBBB.....BBBBB.'

spr_super_run2:
                db 32
                db '....RRRRR.......'
                db '...RRRRRRRRR....'
                db '...BBBSSBS......'
                db '..BSBSSSBSSS....'
                db '..BSBBSSSBSSS...'
                db '..BBSSSSBBBB....'
                db '....SSSSSSS.....'
                db '...RRURRR.......'
                db '..RRRURRURRR....'
                db '.RRRRUUUURRRR...'
                db '.SSRUYUUYURSS...'
                db '.SSSUUUUUUSSS...'
                db '.SSUUUUUUUUSS...'
                db '...RRUUUUURR....'
                db '..RRRUUUUURRR...'
                db '..RRRRUUUURRRR..'
                db '..SSRUUUUUURSS..'
                db '..SS.UUUUUU.SS..'
                db '.....UUUUUU.....'
                db '....UUUUUUUU....'
                db '....UUUUUUUU....'
                db '...UUUUUUUUUU...'
                db '...UUUU..UUUU...'
                db '....UUUU.UUUU...'
                db '....UUUU.UUUU...'
                db '.....UUU.UUU....'
                db '.....UUU.UUU....'
                db '.....UUU.UUU....'
                db '....BBBB.BBBB...'
                db '...BBBBB.BBBBB..'
                db '...BBBBB.BBBBB..'
                db '...BBBBB.BBBBB..'

spr_super_jump:
                db 32
                db '....RRRRR.......'
                db '...RRRRRRRRR....'
                db '...BBBSSBS......'
                db '..BSBSSSBSSS....'
                db '..BSBBSSSBSSS...'
                db '..BBSSSSBBBB....'
                db '....SSSSSSS.....'
                db 'SS.RRURRRR..SS..'
                db 'SSRRRURRURRR....'
                db '.RRRRUUUURRRR...'
                db '..RRUYUUYURR....'
                db '...UUUUUUUU.....'
                db '..UUUUUUUUUU....'
                db '...UUUUUUUU.....'
                db '...UUUUUUUUU....'
                db '..UUUUUUUUUU....'
                db '..UUUUUUUUUU....'
                db '...UUUUUUUUU....'
                db '...UUUUUUUU.....'
                db '....UUUUUUUU....'
                db '....UUUUUUUU....'
                db '...UUUUUUUUUU...'
                db '..UUUU...UUUU...'
                db '.UUUU.....UUUU..'
                db '.UUUU......UUUU.'
                db 'UUUU........UUU.'
                db 'UUUU.........UU.'
                db 'UUU..........UU.'
                db 'BBBBB.....BBBBB.'
                db 'BBBBB.....BBBBB.'
                db 'BBBBB.....BBBBB.'
                db 'BBBBB.....BBBBB.'

sprite_table:
                dw spr_mario_stand, spr_mario_run, spr_mario_run2, spr_mario_jump
                dw spr_goomba_walk, spr_goomba_flat, spr_koopa, spr_shell
                dw spr_mushroom, spr_super_stand, spr_super_run, spr_super_run2
                dw spr_super_jump

; Extended Level 1-1 Map (80 columns x 12 rows = 960 bytes)
original_map:
                ; Row 0 (HUD strip - 80 cols)
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0

                ; Row 1
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0

                ; Row 2 (Flagpole top at col 77)
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,12, 0, 0

                ; Row 3 (High bonus question block at col 48, Flagpole)
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,12, 0, 0

                ; Row 4 (High coins above pits & bridge)
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0,11,11,11, 0, 0, 0, 0, 0, 0, 0, 0,11,11,11, 0, 0, 0
                db  0, 0, 0, 0, 0, 0,11,11,11, 0, 0, 0, 0, 0, 0, 0, 0,12, 0, 0

                ; Row 5 (Flagpole)
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,12, 0, 0

                ; Row 6 (Question blocks, brick platforms & 2nd mushroom block at col 47)
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 2, 2, 3, 2, 2, 0
                db  0,11,11,11, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 2, 4, 2, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 2, 3, 2, 3, 2, 0, 0, 0, 0,10, 0, 0, 0,12, 0, 0

                ; Row 7 (3-tile-high pipes at cols 34-35 & 56-57, stairs, flagpole)
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 7, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 7, 0, 0
                db 11,11,11, 0, 0, 0, 0, 0, 0, 0, 0, 0,10,10, 0, 0, 0,12, 0, 0

                ; Row 8 (2-tile-high pipes at cols 28-29 & 40-41, pipe bodies, stairs, flagpole)
                db  0, 0, 0, 0, 0,11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 6, 7, 0, 0, 0, 0, 8, 9, 0, 0, 0, 0
                db  6, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8, 9, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,10,10,10, 0, 0, 0,12, 0, 0

                ; Row 9 (Pipe bases, 4-step stairs cols 70-73, flagpole base at col 77)
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 8, 9, 0, 0, 0, 0, 8, 9, 0, 0, 0, 0
                db  8, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8, 9, 0, 0
                db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0,10,10,10,10, 0, 0, 0,10, 0, 0

                ; Row 10 (Ground with 3 pits: cols 22-23, cols 53-54, cols 60-62)
                db  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1
                db  1, 1, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1
                db  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 1, 1, 1, 1, 1
                db  0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1

                ; Row 11 (Ground bottom)
                db  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1
                db  1, 1, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1
                db  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 1, 1, 1, 1, 1
                db  0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1

working_map     times MAP_BYTES db 0
number_text     times 8 db 0
key_state       times 128 db 0
key_event       times 128 db 0
tile_bitmaps    times 3328 db 0
hud_image       times 5120 db 0
font_data       times 1024 db 0