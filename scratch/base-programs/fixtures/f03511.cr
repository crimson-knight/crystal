abstract struct Base
end

struct Impl < Base
end

Base.as(Base | Base.class).is_a?(Base | Impl)
