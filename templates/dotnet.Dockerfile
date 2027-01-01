FROM mcr.microsoft.com/dotnet/sdk:__DOTNET__ AS build
WORKDIR /src
COPY *.csproj ./
RUN dotnet restore
COPY . .
RUN dotnet publish -c Release -o /out

FROM mcr.microsoft.com/dotnet/aspnet:__DOTNET__
WORKDIR /app
COPY --from=build /out .
ENV PORT=8080
USER 1000
EXPOSE 8080
CMD export ASPNETCORE_HTTP_PORTS=$PORT && exec dotnet __APP__.dll
