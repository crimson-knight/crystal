{% begin %}
  @[Link("SDL")]
{% end %}
lib LibSDL
  fun init = SDL_Init : Int32
end

LibSDL.init
