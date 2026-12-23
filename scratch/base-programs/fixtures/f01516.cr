@[Link("SDL")]
@[Link("SDLMain")]
{% if flag?(:some_flag) %}
  @[Link(framework: "Cocoa")]
{% end %}
lib LibSDL
  fun init = SDL_Init(flags : UInt32) : Int32
end

LibSDL.init(0_u32)
