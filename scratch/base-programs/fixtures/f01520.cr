@[Link("SDL")]
lib LibSDL
  fun init = SDL_Init(flags : UInt32) : Int32
end

@[Link("SDLMain")]
lib LibSDL
end

LibSDL.init(0_u32)
