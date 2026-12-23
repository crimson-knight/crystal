abstract struct Base
end

struct Impl < Base
end

Base.as(Base | Base.class).as?(Base | Impl).nil?
